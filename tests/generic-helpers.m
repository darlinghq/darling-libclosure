/*
 * Copyright (C) 2026 Lubos Dolezel
 *
 * A compiler can leave copying and releasing the captured objects of a block to the runtime: the block has no copy
 * and dispose functions, and its descriptor says what it captures, in one of four forms. Clang of the Darling SDK does
 * not produce such blocks, so they are written out here (the layout is in Block_private.h).
 * The release of the weak reference is not checked. 64-bit only: the other slices don't have the code.
 * Build without ARC: clang -framework Foundation generic-helpers.m
 */
#import <Foundation/Foundation.h>
#include <Block.h>
#include <stdio.h>

extern void *_NSConcreteStackBlock[];
extern id objc_initWeak(id *, id);
extern id objc_loadWeakRetained(id *);
extern void objc_destroyWeak(id *);

enum { FROM_LAYOUT = 1 << 14, INLINE_INFO = 2 << 14, INFO_STRING = 3 << 14 };

struct descriptor {
	uintptr_t info;	 /* before the address that the block points to */
	uintptr_t flags; /* which form is used */
	uintptr_t size;
	const char *signature;
	uintptr_t layout;
};

struct byref {
	void *isa;
	struct byref *forwarding;
	int32_t flags, size;
	int value;
};

struct literal {
	void *isa;
	int32_t flags, reserved;
	void (*invoke)(void *);
	uintptr_t *descriptor;
	uintptr_t captures[5];
};

static int failures;
static void invoke(void *block) {}

static void expect(const char *form, const char *what, long got, long want)
{
	if (got != want) {
		printf("FAIL %s: %s is %ld, not %ld\n", form, what, got, want);
		failures++;
	}
}

/* The captures are a strong object, a block if the form has them, a __block variable, a weak object and a number. */
static void test(const char *form, struct descriptor d, BOOL hasBlock)
{
	NSObject *strong = [NSObject new], *weak = [NSObject new], *held = [NSObject new];
	__block int calls = 0;
	void (^inner)(void) = ^{ calls += [held retainCount] > 0; };
	struct byref variable = {NULL, &variable, 0, sizeof(variable), 5};
	struct literal block = {_NSConcreteStackBlock, (int32_t)(1u << 31 | 1u << 30), 0, invoke, &d.flags};
	int n = 0, blockAt = 0, byrefAt, weakAt;

	block.captures[n++] = (uintptr_t)strong;
	if (hasBlock)
		block.captures[blockAt = n++] = (uintptr_t)inner;
	block.captures[byrefAt = n++] = (uintptr_t)&variable;
	objc_initWeak((id *)&block.captures[weakAt = n++], weak);
	block.captures[n++] = 42;
	d.size = offsetof(struct literal, captures) + n * sizeof(uintptr_t);
	d.signature = "v8@?0";

	struct literal *copy = (struct literal *)Block_copy((void (^)(void))&block);
	expect(form, "the strong object's retain count after the copy", [strong retainCount], 2);
	if (hasBlock) {
		id heap = (id)copy->captures[blockAt];
		expect(form, "whether the captured block moved to the heap", heap != (id)inner, 1);
		((void (^)(void))heap)();
		expect(form, "the number of calls of the captured block", calls, 1);
		expect(form, "the retain count of the captured block's object", [held retainCount], 2);
	}
	struct byref *moved = (struct byref *)copy->captures[byrefAt];
	expect(form, "whether the __block variable moved to the heap", moved != &variable && variable.forwarding == moved, 1);
	expect(form, "the value of the __block variable", moved->value, 5);
	expect(form, "the references to the __block variable", moved->flags & 0xfffe, 4); /* two for each */
	expect(form, "the number", copy->captures[n - 1], 42);

	/* The copy has its own weak reference, which becomes nil with the object. */
	objc_destroyWeak((id *)&block.captures[weakAt]);
	id loaded = objc_loadWeakRetained((id *)&copy->captures[weakAt]);
	expect(form, "whether the weak object is there", loaded == weak, 1);
	[loaded release];
	[weak release];
	expect(form, "whether the weak object is gone", objc_loadWeakRetained((id *)&copy->captures[weakAt]) == nil, 1);

	Block_release((void (^)(void))copy);
	expect(form, "the strong object's retain count after the release", [strong retainCount], 1);
	expect(form, "the retain count of the captured block's object after the release", [held retainCount], 1);
	expect(form, "the references to the __block variable after the release", moved->flags & 0xfffe, 2);
	if (variable.forwarding != &variable)
		_Block_object_dispose(&variable, 8 /* BLOCK_FIELD_IS_BYREF */);
	[strong release];
	[held release];
}

int main(void)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	/* One digit for each kind of capture: strong objects, __block variables, weak objects. */
	test("layout number", (struct descriptor){.flags = FROM_LAYOUT, .layout = 0x111}, NO);
	/* One byte for each: the kind and the number of captures less one. */
	test("layout string", (struct descriptor){.flags = FROM_LAYOUT, .layout = (uintptr_t)"\x30\x40\x50"}, NO);
	/* One digit for each, from the third: strong objects, blocks, __block variables, weak objects. */
	test("helper number", (struct descriptor){.flags = INLINE_INFO, .info = 0x111100}, YES);
	/* The first byte is not used. */
	test("helper string", (struct descriptor){.flags = INFO_STRING, .info = (uintptr_t)"\xff\x30\x40\x50\x60"}, YES);
	puts(failures ? "FAIL" : "PASS");
	return failures != 0;
}
