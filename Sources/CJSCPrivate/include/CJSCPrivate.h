// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#ifndef CJSC_PRIVATE_H
#define CJSC_PRIVATE_H

#include <JavaScriptCore/JavaScriptCore.h>

// `JSContextGroupSetExecutionTimeLimit` is the watchdog the TransformEngine arms to
// abort a runaway user script (CLAUDE.md §6: never hang the app). The symbol is
// exported by the JavaScriptCore framework binary (it is in JavaScriptCore.tbd), but
// it is declared only in WebKit's PRIVATE header `JSContextRefPrivate.h`, which the
// macOS SDK does not ship. So the public Swift `import JavaScriptCore` cannot see it.
//
// We re-declare the exact prototype here behind a public C interface; the linker
// resolves it against JavaScriptCore at link time (the framework is linked via this
// target's linkerSettings). This is the sanctioned way to call an exported-but-
// header-less framework symbol without reaching for the unstable `@_silgen_name`
// Swift attribute on a security-critical path.
//
// The callback returns `true` to terminate a script that has run past `limit`
// (the JSShouldTerminateCallback contract); `context` is passed back to the callback.
typedef bool (*CNShouldTerminateCallback)(JSContextRef ctx, void *context);

JS_EXPORT void JSContextGroupSetExecutionTimeLimit(JSContextGroupRef group,
                                                   double limit,
                                                   CNShouldTerminateCallback callback,
                                                   void *context);

#endif /* CJSC_PRIVATE_H */
