// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 krotname
//
// Toolbar icon generator for the macOS port: runs the UPSTREAM pixel art
// (src/IconArt.h, extracted verbatim from PluginDefinition.cpp) and writes
// each 16x16 icon as a PNG scaled x4 with nearest-neighbour sampling, in a
// light and a dark variant, for every ToolbarIconKind. The host loads the
// PNGs by filename hint and probes the matching *_dark.png in dark mode.
//
// Regenerate with:  make mdte_icons && ./build/mdte_icons resources/icons
//
// clang++ -std=c++17 -fobjc-arc tools/make_toolbar_icons.mm -Isrc \
//     -framework Cocoa -o make_toolbar_icons

#include "IconArt.h"

#import <Cocoa/Cocoa.h>
#include <cstdio>
#include <cstring>
#include <string>

using namespace MarkdownTablePlugin;
using icons::ToolbarIconKind;

static const struct { ToolbarIconKind kind; const char *name; } kIcons[] = {
    { ToolbarIconKind::TableFitWidth,        "mdte-fit-width" },
    { ToolbarIconKind::TableAutoFitWidth,    "mdte-auto-fit-width" },
    { ToolbarIconKind::TableAlign,           "mdte-align" },
    { ToolbarIconKind::TableAutoAlign,       "mdte-auto-align" },
    { ToolbarIconKind::TableNextCell,        "mdte-next-cell" },
    { ToolbarIconKind::TablePreviousCell,    "mdte-previous-cell" },
    { ToolbarIconKind::TableInsertRow,       "mdte-insert-row" },
    { ToolbarIconKind::TableDeleteRow,       "mdte-delete-row" },
    { ToolbarIconKind::TableInsertColumn,    "mdte-insert-column" },
    { ToolbarIconKind::TableDeleteColumn,    "mdte-delete-column" },
    { ToolbarIconKind::TableNarrowColumn,    "mdte-narrow-column" },
    { ToolbarIconKind::TableWidenColumn,     "mdte-widen-column" },
    { ToolbarIconKind::TableMoveRowUp,       "mdte-move-row-up" },
    { ToolbarIconKind::TableMoveRowDown,     "mdte-move-row-down" },
    { ToolbarIconKind::TableMoveColumnLeft,  "mdte-move-column-left" },
    { ToolbarIconKind::TableMoveColumnRight, "mdte-move-column-right" },
    { ToolbarIconKind::TableSortAscending,   "mdte-sort-ascending" },
    { ToolbarIconKind::TableSortDescending,  "mdte-sort-descending" },
    { ToolbarIconKind::TableConvertDelimited,"mdte-convert-delimited" },
    { ToolbarIconKind::TableInsertTable,     "mdte-insert-table" },
};

static bool writeIcon(NSString *path, ToolbarIconKind kind, bool darkMode, int scale)
{
    std::uint32_t pixels[16 * 16];
    icons::drawMarkdownToolbarIcon(pixels, darkMode, kind);

    const int side = 16 * scale;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side
                   bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                  colorSpaceName:NSDeviceRGBColorSpace
                     bytesPerRow:side * 4 bitsPerPixel:32];
    if (!rep) return false;
    unsigned char *data = rep.bitmapData;
    for (int y = 0; y < side; ++y) {
        for (int x = 0; x < side; ++x) {
            const std::uint32_t argb = pixels[(y / scale) * 16 + (x / scale)];
            unsigned char *p = data + (std::size_t)y * side * 4 + (std::size_t)x * 4;
            p[0] = (argb >> 16) & 0xFF; // R
            p[1] = (argb >> 8) & 0xFF;  // G
            p[2] = argb & 0xFF;         // B
            p[3] = (argb >> 24) & 0xFF; // A
        }
    }
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return png && [png writeToFile:path atomically:YES];
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSString *outDir = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : @"resources/icons";
        [[NSFileManager defaultManager] createDirectoryAtPath:outDir
                                  withIntermediateDirectories:YES attributes:nil error:nil];
        int written = 0;
        for (const auto &icon : kIcons) {
            NSString *light = [outDir stringByAppendingFormat:@"/%s.png", icon.name];
            NSString *dark = [outDir stringByAppendingFormat:@"/%s_dark.png", icon.name];
            if (!writeIcon(light, icon.kind, false, 4) || !writeIcon(dark, icon.kind, true, 4)) {
                std::fprintf(stderr, "failed: %s\n", icon.name);
                return 1;
            }
            written += 2;
        }
        std::printf("wrote %d icons to %s\n", written, outDir.UTF8String);
    }
    return 0;
}
