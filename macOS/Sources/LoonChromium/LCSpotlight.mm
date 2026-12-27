// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "LoonChromium.h"
#import "LCPrivate.h"

#import <CoreServices/CoreServices.h>

#include <cstring>
#include <dlfcn.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>

@implementation LCSpotlight {
    NSTimeInterval _limit;
    /// Guards every variable below, and wakes held calls when `givesNoAnswer` ends.
    NSCondition *_state;
    dispatch_queue_t _line;
    /// Calls whose caller stopped waiting and that have not come back, or not had their turn, since.
    NSUInteger _overdue;
    NSUInteger _asked;
    BOOL _givesNoAnswer;
}

+ (LCSpotlight *)shared {
    static LCSpotlight *shared = [[LCSpotlight alloc] initWithLimit:2];
    return shared;
}

- (instancetype)initWithLimit:(NSTimeInterval)limit {
    if ((self = [super init])) {
        _limit = limit;
        _state = [[NSCondition alloc] init];
        // A caller waits on a semaphore, which lends the line no priority, so the line has a high one of its own:
        // at a background one a busy Mac would let a healthy Spotlight's answer miss the limit.
        _line = dispatch_queue_create("app.loon.spotlight", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    }
    return self;
}

- (id)ask:(id (^)(void))ask {
    [_state lock];
    _asked += 1;
    const BOOL silent = _overdue > 0;
    [_state unlock];
    if (silent) return nil;

    __block id answer = nil;
    __block BOOL answered = NO;
    __block BOOL overdue = NO;
    NSCondition *state = _state;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(_line, ^{
        [state lock];
        while (self->_givesNoAnswer) [state wait];
        const BOOL wanted = !overdue;
        [state unlock];
        id made = wanted ? ask() : nil;
        [state lock];
        if (overdue) {
            self->_overdue -= 1;
        } else {
            answer = made;
            answered = YES;
        }
        [state unlock];
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(_limit * NSEC_PER_SEC)));
    [state lock];
    if (!answered) {
        overdue = YES;
        _overdue += 1;
    }
    id result = answer;
    [state unlock];
    return result;
}

- (NSUInteger)asked {
    [_state lock];
    const NSUInteger asked = _asked;
    [_state unlock];
    return asked;
}

- (BOOL)givesNoAnswer {
    [_state lock];
    const BOOL held = _givesNoAnswer;
    [_state unlock];
    return held;
}

- (void)setGivesNoAnswer:(BOOL)givesNoAnswer {
    [_state lock];
    _givesNoAnswer = givesNoAnswer;
    [_state broadcast];
    [_state unlock];
}

@end

// MARK: - Chromium's call

namespace {

/// What Chromium's framework calls in place of `MDItemCreate`.
MDItemRef LimitedMDItemCreate(CFAllocatorRef, CFStringRef path) {
    NSString *file = [(__bridge NSString *)path copy];
    // The default allocator, not the caller's: a call that comes back late runs after the caller has gone on.
    id item = [LCSpotlight.shared ask:^id {
        return CFBridgingRelease(MDItemCreate(kCFAllocatorDefault, (__bridge CFStringRef)file));
    }];
    return (MDItemRef)CFBridgingRetain(item);
}

/// Points every import of `symbol` in a loaded image at `replacement`, and returns how many it changed. An image
/// reaches a function of another through a pointer the loader filled in; the image's indirect symbol table names
/// the symbol each such pointer is for.
NSUInteger RebindImport(const mach_header_64 *image, const char *symbol, void *replacement) {
    if (image->magic != MH_MAGIC_64) return 0;
    const segment_command_64 *text = nullptr;
    const segment_command_64 *linkedit = nullptr;
    const symtab_command *symtab = nullptr;
    const dysymtab_command *dysymtab = nullptr;
    auto next = [](const load_command *command) {
        return reinterpret_cast<const load_command *>(reinterpret_cast<const char *>(command) + command->cmdsize);
    };
    const load_command *first = reinterpret_cast<const load_command *>(image + 1);
    const load_command *command = first;
    for (uint32_t index = 0; index < image->ncmds; index++, command = next(command)) {
        if (command->cmd == LC_SEGMENT_64) {
            auto segment = reinterpret_cast<const segment_command_64 *>(command);
            if (strcmp(segment->segname, SEG_TEXT) == 0) text = segment;
            if (strcmp(segment->segname, SEG_LINKEDIT) == 0) linkedit = segment;
        } else if (command->cmd == LC_SYMTAB) {
            symtab = reinterpret_cast<const symtab_command *>(command);
        } else if (command->cmd == LC_DYSYMTAB) {
            dysymtab = reinterpret_cast<const dysymtab_command *>(command);
        }
    }
    if (!text || !linkedit || !symtab || !dysymtab) return 0;

    // The tables are named by their place in the file; the link-edit segment says where the file's end was loaded.
    const intptr_t slide = reinterpret_cast<intptr_t>(image) - static_cast<intptr_t>(text->vmaddr);
    const char *file = reinterpret_cast<const char *>(slide + linkedit->vmaddr - linkedit->fileoff);
    auto symbols = reinterpret_cast<const nlist_64 *>(file + symtab->symoff);
    const char *names = file + symtab->stroff;
    auto indirect = reinterpret_cast<const uint32_t *>(file + dysymtab->indirectsymoff);

    NSUInteger changed = 0;
    command = first;
    for (uint32_t index = 0; index < image->ncmds; index++, command = next(command)) {
        if (command->cmd != LC_SEGMENT_64) continue;
        auto segment = reinterpret_cast<const segment_command_64 *>(command);
        auto section = reinterpret_cast<const section_64 *>(segment + 1);
        for (uint32_t number = 0; number < segment->nsects; number++, section++) {
            const uint32_t type = section->flags & SECTION_TYPE;
            if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
            void **pointers = reinterpret_cast<void **>(slide + section->addr);
            const uint32_t *entries = indirect + section->reserved1;
            for (uint64_t slot = 0; slot < section->size / sizeof(void *); slot++) {
                const uint32_t entry = entries[slot];
                if ((entry & (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) || entry >= symtab->nsyms) continue;
                if (strcmp(names + symbols[entry].n_un.n_strx, symbol) != 0) continue;
                // The loader makes such a segment read-only once it has filled it in.
                const bool sealed = segment->flags & SG_READ_ONLY;
                const vm_address_t address = reinterpret_cast<vm_address_t>(&pointers[slot]);
                if (sealed && vm_protect(mach_task_self(), address, sizeof(void *), false,
                                         VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) continue;
                pointers[slot] = replacement;
                if (sealed) vm_protect(mach_task_self(), address, sizeof(void *), false, VM_PROT_READ);
                changed += 1;
            }
        }
    }
    return changed;
}

}  // namespace

BOOL LCLimitChromiumSpotlightCalls(const char *framework) {
    void *handle = dlopen(framework, RTLD_LAZY | RTLD_NOLOAD);
    if (!handle) return NO;
    Dl_info found;
    void *exported = dlsym(handle, "cef_api_hash");
    const BOOL located = exported && dladdr(exported, &found) && found.dli_fbase;
    dlclose(handle);
    if (!located) return NO;
    return RebindImport(static_cast<const mach_header_64 *>(found.dli_fbase), "_MDItemCreate",
                        reinterpret_cast<void *>(&LimitedMDItemCreate)) > 0;
}
