// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 krotname
//
// Markdown Table Editor for Nextpad++ (macOS)
//
// Port of krotname/NppMarkdownTableEditor 11.2.2 (GPL-3.0-or-later, pinned
// 16ab7cf). The table engine (MarkdownTableCore), the auto-format
// coordinator, the localization tables, the extracted plugin logic
// (PluginLogic) and the icon pixel art (IconArt) are upstream code; this
// file replaces the Windows plumbing of PluginDefinition.cpp:
//
//   - window subclassing for resize detection -> NSWindow/NSView
//     notifications plus a width poll, debounced through the same
//     AutoFormatCoordinator::scheduleResize/takeResize protocol;
//   - the Win32 "Insert table..." and word-wrap-warning windows -> native
//     modal NSPanels built from the same localized UiText strings;
//   - HICON toolbar registration -> the host's icon-filename hints (the
//     PNGs in resources/ are generated from the upstream pixel art by
//     tools/make_toolbar_icons.mm); like the Windows build, only the four
//     main commands get toolbar buttons (upstream issue #11);
//   - GetClientRect width measurement -> the focused editor view's frame;
//   - the VK_RETURN subclass hook that keeps the caret column when Enter
//     re-aligns a table -> a local NSEvent key monitor;
//   - NPPM_GETNATIVELANGFILENAME (not handled by this host) -> the host's
//     own language preference read from the application defaults.
//
// Deliberate differences from Windows, with reasons:
//   - SCN_ZOOM and NPPN_GLOBALMODIFIED are not forwarded/sent by this host;
//     zoom and external edits are covered by the width poll and by the
//     forwarded SCN_MODIFIED/SCN_UPDATEUI.
//   - Menu items are not greyed out while an auto mode owns a command (the
//     host has no plugin menu-enable API); the commands check their policy
//     and no-op exactly as on Windows, and the checkmarks work.
//   - The punctuation shortcuts use ASCII character codes instead of
//     VK_OEM_* scancodes (same physical keys, Ctrl+Alt+Shift chords).
//
// Only the published plugin interface is used; no host changes.

#include "NppPluginInterfaceMac.h"
#include "Scintilla.h"

#include "MarkdownTableCore.h"
#include "AutoFormatCoordinator.h"
#include "PluginCommands.h"
#include "PluginLocalization.h"
#include "PluginSettings.h"
#include "PluginLogic.h"

#import <Cocoa/Cocoa.h>
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <limits>
#include <string>
#include <vector>

#ifndef MDTE_VERSION_STR
#define MDTE_VERSION_STR "dev"
#endif

using namespace MarkdownTablePlugin;
// Explicit using-declarations (not a using-directive): logic:: keeps its own
// Win32-flavoured typedefs for the verbatim bodies, which must not become
// ambiguous with the host interface's global LRESULT/Sci_Position.
using logic::CellCaretSnapshot;
using logic::CellCaretPosition;
using logic::DocumentTableRange;
using logic::DocumentTableReplacement;
using logic::automaticDocumentByteLimit;
using logic::automaticDocumentLineLimit;
using logic::automaticDocumentOutputByteLimit;
using logic::automaticTableByteLimit;
using logic::automaticTableLineLimit;
using logic::tableSizeMaxColumns;
using logic::tableSizeMaxRows;
using logic::fitToWindowResizeDelayMs;
using logic::shouldTryQueuedInitialAutoTableFormatForNotification;
using logic::shouldDeferInitialAutoTableFormatForDocumentLength;
using logic::scintillaModificationShouldRunAutoTableFormat;
using logic::standardWordWrapEnabledForMode;
using logic::shouldShowWordWrapAutoFitWarning;
using logic::shouldPreserveEnterColumn;
using logic::shouldMoveCaretToTarget;
using logic::chooseEol;
using logic::joinLines;
using logic::offsetForLineColumn;
using logic::delimitedReplacementText;
using logic::startsWithTablePipe;
using logic::isDelimitedLine;
using logic::captureLogicalCellCaret;
using logic::cellCaretPositionInLines;
using logic::ensureTrailingCellCaretSpaces;
using logic::findDocumentTableRanges;
using logic::automaticTableWorkAllowed;
using logic::applyWrappedToWidthUntilStable;
using logic::coreIndex;
using logic::coreActionForPluginAction;
using logic::shouldFitToWindowAfterAction;

// macOS port addition: one extra menu item, "Toolbar buttons...", opens the
// per-command toolbar chooser (the ComparePlus pattern). The upstream command
// table and localization stay untouched; this item is English-only.
static const std::size_t toolbarChooserCommandIndex = commandCount;
static const std::size_t funcItemCount = commandCount + 1;
static FuncItem funcItem[funcItemCount];
NppData nppData;

// ── Host access shim ─────────────────────────────────────────────────────

using HWND = NppHandle;
typedef uintptr_t uptr_t;

static intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0)
{
    return nppData._sendMessage ? nppData._sendMessage(nppData._nppHandle, msg, w, l) : 0;
}

static LRESULT sciSend(HWND h, UINT m, WPARAM w = 0, LPARAM l = 0)
{
    return h ? nppData._sendMessage(h, m, w, l) : 0;
}

// The upstream code spells editor calls ::SendMessage(scintilla, ...). The
// interface header ships a similar convenience macro; ours adds a null check.
#undef SendMessage
#define SendMessage(h, m, w, l) sciSend((HWND)(h), (m), (WPARAM)(w), (LPARAM)(l))

static HWND currentScintilla()
{
    int which = -1;
    nppData._sendMessage(nppData._nppHandle, NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    if (which == -1) return 0;
    return which == 1 ? nppData._scintillaSecondHandle : nppData._scintillaMainHandle;
}

static EditorView editorView(HWND scintilla)
{
    return scintilla == nppData._scintillaSecondHandle ? EditorView::Secondary : EditorView::Main;
}

// ── UTF-8 <-> wide (the localization tables are wchar_t) ────────────────

static std::string narrow(const wchar_t *text)
{
    if (!text) return std::string();
    std::string out;
    for (const wchar_t *p = text; *p; ++p) {
        const unsigned int ch = (unsigned int)*p;
        if (ch < 0x80) out += (char)ch;
        else if (ch < 0x800) {
            out += (char)(0xC0 | (ch >> 6));
            out += (char)(0x80 | (ch & 0x3F));
        } else if (ch < 0x10000) {
            out += (char)(0xE0 | (ch >> 12));
            out += (char)(0x80 | ((ch >> 6) & 0x3F));
            out += (char)(0x80 | (ch & 0x3F));
        } else {
            out += (char)(0xF0 | (ch >> 18));
            out += (char)(0x80 | ((ch >> 12) & 0x3F));
            out += (char)(0x80 | ((ch >> 6) & 0x3F));
            out += (char)(0x80 | (ch & 0x3F));
        }
    }
    return out;
}

static NSString *nsText(const wchar_t *text)
{
    return [NSString stringWithUTF8String:narrow(text).c_str()] ?: @"";
}

// Copy UTF-8 into a FuncItem name without cutting a multi-byte sequence.
static void copyMenuName(char *dest, const std::string &name)
{
    std::size_t n = std::min(name.size(), (std::size_t)(NPP_MENU_ITEM_SIZE - 1));
    while (n > 0 && ((unsigned char)name[n] & 0xC0) == 0x80)
        --n;
    memcpy(dest, name.data(), n);
    dest[n] = '\0';
}

// ── Runtime state (upstream PluginRuntimeState minus the Win32 handles) ──

static const UiText &uiText();

struct PluginRuntimeState
{
    AutoFormatCoordinator autoFormat;
    PluginLocalization localization;
    PluginSettings settings;
    bool wordWrapWarningComboActive = false;
    bool autoFormatSettingsLoaded = false;
};
static PluginRuntimeState g_runtime;

static uptr_t currentBufferId()
{
    if (!nppData._nppHandle) return 0;
    return (uptr_t)npp(NPPM_GETCURRENTBUFFERID);
}

static bool selectionEmpty(HWND scintilla)
{
    if (!scintilla) return false;
    return SendMessage(scintilla, SCI_GETSELECTIONSTART, 0, 0) ==
           SendMessage(scintilla, SCI_GETSELECTIONEND, 0, 0);
}

static void cancelFitToWindowResizeTimers();

struct PluginEditGuard
{
    PluginEditGuard()
    {
        g_runtime.autoFormat.beginPluginEdit(currentBufferId());
        cancelFitToWindowResizeTimers();
    }
    ~PluginEditGuard()
    {
        g_runtime.autoFormat.endPluginEdit();
        cancelFitToWindowResizeTimers();
    }
    PluginEditGuard(const PluginEditGuard &) = delete;
    PluginEditGuard &operator=(const PluginEditGuard &) = delete;
};

static const UiText &uiText() { return g_runtime.localization.uiText(); }
// Windows menus render "Name\tCtrl+..." with the accelerator right-aligned;
// on macOS the native keyEquivalent shows the chord, so the menu title is
// the bare localized command text (upstream commandText, not commandMenuText).
static const wchar_t *commandMenuText(std::size_t index) { return g_runtime.localization.commandText(index); }

static void applyCommandNames()
{
    for (std::size_t index = 0; index < commandCount; ++index)
        copyMenuName(funcItem[index]._itemName, narrow(commandMenuText(index)));
}

static void setUiLanguage(UiLanguage language)
{
    g_runtime.localization.setLanguage(language);
    applyCommandNames();
}

static void showMessage(const wchar_t *message)
{
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = nsText(uiText().pluginMenuName);
    alert.informativeText = nsText(message);
    [alert runModal];
}

// ── Settings path and persistence ────────────────────────────────────────

static std::wstring widenPath(const std::string &path)
{
    std::wstring wide;
    wide.reserve(path.size());
    for (std::size_t i = 0; i < path.size(); ++i)
        wide.push_back((wchar_t)(unsigned char)path[i]);
    return wide;
}

static std::wstring pluginConfigFilePath()
{
    if (!nppData._nppHandle) return std::wstring();
    char dir[1024] = {0};
    if (npp(NPPM_GETPLUGINSCONFIGDIR, sizeof dir, (LPARAM)dir) <= 0 || !dir[0])
        return std::wstring();
    std::string path(dir);
    if (path.empty()) return std::wstring();
    if (path[path.size() - 1] != '/') path += "/";
    path += "MarkdownTableEditor.ini";
    return widenPath(path);
}

static bool wordWrapAutoFitWarningSuppressed()
{
    return g_runtime.settings.wordWrapAutoFitWarningSuppressed(pluginConfigFilePath());
}

static void setWordWrapAutoFitWarningSuppressed(bool suppressed)
{
    g_runtime.settings.setWordWrapAutoFitWarningSuppressed(pluginConfigFilePath(), suppressed);
}

// Power is applied first: enabling it forces Light on, as when the user toggles it.
static void applyAutoFormatSettings(const std::wstring &path)
{
    g_runtime.autoFormat.setAutoFitEnabled(g_runtime.settings.autoFitEnabled(path));
    g_runtime.autoFormat.setAutoAlignEnabled(g_runtime.settings.autoAlignEnabled(path));
    g_runtime.autoFormatSettingsLoaded = !path.empty();
}

static void saveAutoFormatSettings()
{
    if (!g_runtime.settings.setAutoFormatEnabled(pluginConfigFilePath(),
            g_runtime.autoFormat.autoFitEnabled(), g_runtime.autoFormat.autoAlignEnabled())
        && nppData._nppHandle) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = nsText(uiText().pluginMenuName);
        alert.informativeText = @"Could not save automatic formatting settings. The change applies "
                                @"only to this session; previously saved settings may return after "
                                @"restarting Nextpad++. Check write access to the plugin "
                                @"configuration directory.";
        [alert runModal];
    }
}

// ── Localization source (host language preference) ───────────────────────

namespace MarkdownTablePlugin
{
// The Windows build falls back to reading %APPDATA%\Notepad++\nativeLang.xml.
// This host keeps its UI language in the application defaults (the same
// process), as the stem of the Windows localization file name.
std::string nativeLangFileNameFromDisk()
{
    NSString *language = [[NSUserDefaults standardUserDefaults] stringForKey:@"language"];
    if (!language.length) return std::string();
    return std::string(language.UTF8String) + ".xml";
}
}

static std::string nativeLangFileName()
{
    if (!nppData._nppHandle) return std::string();
    const LRESULT required = npp(NPPM_GETNATIVELANGFILENAME);
    if (required <= 0) return std::string();
    std::vector<char> buffer((std::size_t)required + 1, '\0');
    const LRESULT copied = npp(NPPM_GETNATIVELANGFILENAME, buffer.size(), (LPARAM)&buffer[0]);
    if (copied <= 0) return std::string();
    return std::string(&buffer[0], (std::size_t)copied);
}

static std::string resolvedNativeLangFileName()
{
    const std::string fromHost = nativeLangFileName();
    if (!fromHost.empty()) return fromHost;
    return nativeLangFileNameFromDisk();
}

static void refreshUiLanguageState()
{
    setUiLanguage(languageFromNativeLangFileName(resolvedNativeLangFileName()));
}

// ── Editor text plumbing (upstream helpers through the shim) ─────────────

static std::string getRangeText(HWND scintilla, Sci_Position start, Sci_Position end)
{
    if (end <= start) return std::string();
    const std::size_t length = (std::size_t)(end - start);
    std::vector<char> buffer(length + 1, '\0');
    Sci_TextRangeFull range;
    range.chrg.cpMin = start;
    range.chrg.cpMax = end;
    range.lpstrText = &buffer[0];
    const LRESULT copied = SendMessage(scintilla, SCI_GETTEXTRANGEFULL, 0, (LPARAM)&range);
    if (copied <= 0) return std::string();
    return std::string(&buffer[0], (std::size_t)copied);
}

static Sci_Position lineStartPosition(HWND scintilla, std::size_t line)
{
    const LRESULT position = SendMessage(scintilla, SCI_POSITIONFROMLINE, line, 0);
    return position < 0 ? 0 : (Sci_Position)position;
}

static Sci_Position lineEndPosition(HWND scintilla, std::size_t line)
{
    const LRESULT position = SendMessage(scintilla, SCI_GETLINEENDPOSITION, line, 0);
    return position < 0 ? lineStartPosition(scintilla, line) : (Sci_Position)position;
}

static std::string getLineText(HWND scintilla, std::size_t line)
{
    return getRangeText(scintilla, lineStartPosition(scintilla, line), lineEndPosition(scintilla, line));
}

static std::string getSelectedText(HWND scintilla)
{
    const LRESULT lengthResult = SendMessage(scintilla, SCI_GETSELTEXT, 0, 0);
    if (lengthResult <= 0) return std::string();
    std::vector<char> buffer((std::size_t)lengthResult + 1, '\0');
    SendMessage(scintilla, SCI_GETSELTEXT, 0, (LPARAM)&buffer[0]);
    return std::string(&buffer[0]);
}

static std::string currentEol(HWND scintilla)
{
    const LRESULT mode = SendMessage(scintilla, SCI_GETEOLMODE, 0, 0);
    if (mode == SC_EOL_LF) return "\n";
    if (mode == SC_EOL_CR) return "\r";
    return "\r\n";
}

class ScintillaUndoAction
{
public:
    explicit ScintillaUndoAction(HWND scintilla) : scintilla_(scintilla)
    {
        if (scintilla_) SendMessage(scintilla_, SCI_BEGINUNDOACTION, 0, 0);
    }
    ~ScintillaUndoAction()
    {
        if (scintilla_) SendMessage(scintilla_, SCI_ENDUNDOACTION, 0, 0);
    }
    ScintillaUndoAction(const ScintillaUndoAction &) = delete;
    ScintillaUndoAction &operator=(const ScintillaUndoAction &) = delete;
private:
    HWND scintilla_;
};

static std::string separatorAfterLine(HWND scintilla, std::size_t line, std::size_t lineCount)
{
    if (line + 1 >= lineCount) return std::string();
    return getRangeText(scintilla, lineEndPosition(scintilla, line), lineStartPosition(scintilla, line + 1));
}

static std::string chooseEolFromDocument(HWND scintilla, std::size_t first, std::size_t last, std::size_t lineCount)
{
    for (std::size_t i = first; i <= last && i < lineCount; ++i) {
        const std::string separator = separatorAfterLine(scintilla, i, lineCount);
        if (!separator.empty()) return separator;
    }
    return currentEol(scintilla);
}

static std::vector<std::string> readDocumentLines(HWND scintilla, std::size_t lineCount)
{
    std::vector<std::string> lines;
    lines.reserve(lineCount);
    for (std::size_t i = 0; i < lineCount; ++i)
        lines.push_back(getLineText(scintilla, i));
    return lines;
}

static Sci_Position documentLength(HWND scintilla)
{
    const LRESULT length = SendMessage(scintilla, SCI_GETLENGTH, 0, 0);
    return length < 0 ? 0 : (Sci_Position)length;
}

static Sci_Position safeLinePosition(HWND scintilla, Sci_Position position)
{
    const Sci_Position length = documentLength(scintilla);
    if (length <= 0 || position < 0) return 0;
    return position > length ? length : position;
}

static bool isLineStart(HWND scintilla, Sci_Position position)
{
    if (position <= 0) return true;
    const LRESULT line = SendMessage(scintilla, SCI_LINEFROMPOSITION, safeLinePosition(scintilla, position), 0);
    if (line < 0) return true;
    return lineStartPosition(scintilla, (std::size_t)line) == position;
}

static bool isLineEnd(HWND scintilla, Sci_Position position)
{
    if (position >= documentLength(scintilla)) return true;
    const LRESULT line = SendMessage(scintilla, SCI_LINEFROMPOSITION, safeLinePosition(scintilla, position), 0);
    if (line < 0) return true;
    return lineEndPosition(scintilla, (std::size_t)line) == position;
}

static std::string chooseEolForInsertion(HWND scintilla, Sci_Position start, Sci_Position end)
{
    const LRESULT lineCountResult = SendMessage(scintilla, SCI_GETLINECOUNT, 0, 0);
    if (lineCountResult <= 0) return currentEol(scintilla);
    const std::size_t lineCount = (std::size_t)lineCountResult;
    const LRESULT startLineResult = SendMessage(scintilla, SCI_LINEFROMPOSITION, safeLinePosition(scintilla, start), 0);
    const LRESULT endLineResult = SendMessage(scintilla, SCI_LINEFROMPOSITION, safeLinePosition(scintilla, end), 0);
    if (startLineResult < 0 || endLineResult < 0) return currentEol(scintilla);

    std::size_t firstLine = (std::size_t)std::min(startLineResult, endLineResult);
    std::size_t lastLine = (std::size_t)std::max(startLineResult, endLineResult);
    if (firstLine >= lineCount) firstLine = lineCount - 1;
    if (lastLine >= lineCount) lastLine = lineCount - 1;
    if (start != end && lastLine > firstLine && end == lineStartPosition(scintilla, lastLine))
        --lastLine;
    return chooseEolFromDocument(scintilla, firstLine, lastLine, lineCount);
}

// ── Width measurement (replaces GetClientRect on the editor HWND) ────────

// The editor view of the pane the plugin handle routes to. AppKit lookup,
// in process: the focused SCIContentView when there is one, otherwise the
// single visible editor content view of the main window.
static NSView *currentEditorContentView()
{
    Class cls = NSClassFromString(@"SCIContentView");
    if (!cls) return nil;
    NSWindow *win = NSApp.mainWindow ?: NSApp.keyWindow;
    if (!win) return nil;
    NSResponder *responder = win.firstResponder;
    if ([responder isKindOfClass:cls]) return (NSView *)responder;

    NSView *found = nil;
    int count = 0;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:win.contentView];
    while (stack.count) {
        NSView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:cls] && !v.isHiddenOrHasHiddenAncestor) {
            found = v;
            ++count;
            continue;
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return count == 1 ? found : nil;
}

static int availableTextPixelWidth(HWND scintilla)
{
    if (!scintilla) return 0;
    NSView *view = currentEditorContentView();
    if (!view) return 0;
    NSScrollView *scroll = view.enclosingScrollView;
    const int clientWidth = (int)(scroll ? scroll.contentView.bounds.size.width
                                         : view.bounds.size.width);
    if (clientWidth <= 0) return 0;

    // Same approach as upstream: the x of the current line's first character
    // gives the left text edge (margins included), a small safety margin is
    // reserved on the right.
    int textLeft = 0;
    const LRESULT currentPos = SendMessage(scintilla, SCI_GETCURRENTPOS, 0, 0);
    const LRESULT currentLine = SendMessage(scintilla, SCI_LINEFROMPOSITION, currentPos, 0);
    if (currentLine >= 0) {
        const LRESULT lineStart = SendMessage(scintilla, SCI_POSITIONFROMLINE, currentLine, 0);
        const LRESULT lineStartX = SendMessage(scintilla, SCI_POINTXFROMPOSITION, 0, lineStart);
        if (lineStartX > 0 && lineStartX < clientWidth)
            textLeft = (int)lineStartX;
    }

    const int safeMargin = 10;
    const int availableWidth = clientWidth - textLeft - safeMargin;
    return availableWidth > 0 ? availableWidth : 0;
}

static std::size_t availableDisplayColumns(HWND scintilla)
{
    const int availableWidth = availableTextPixelWidth(scintilla);
    if (availableWidth <= 0) return 120;
    const std::string sample(120, '0');
    const LRESULT sampleWidth = SendMessage(scintilla, SCI_TEXTWIDTH, 0, (LPARAM)sample.c_str());
    if (sampleWidth <= 0) return 120;
    const std::size_t columns = (std::size_t)(((long long)availableWidth * (long long)sample.size()) / sampleWidth);
    return std::max(columns, (std::size_t)1);
}

static bool tableFitsAvailableWidth(HWND scintilla, const std::vector<std::string> &lines)
{
    const int availableWidth = availableTextPixelWidth(scintilla);
    if (availableWidth <= 0) return true;
    for (std::size_t i = 0; i < lines.size(); ++i) {
        if (SendMessage(scintilla, SCI_TEXTWIDTH, 0, (LPARAM)lines[i].c_str()) > availableWidth)
            return false;
    }
    return true;
}

static MarkdownTable::EditResult applyWrappedToVisibleWidth(HWND scintilla, const MarkdownTable::EditResult &edit)
{
    std::size_t columns = availableDisplayColumns(scintilla);
    MarkdownTable::EditResult best;
    for (std::size_t attempt = 0; attempt < 32; ++attempt) {
        MarkdownTable::EditResult wrapped = applyWrappedToWidthUntilStable(
            edit.lines, coreIndex(edit.targetRow), coreIndex(edit.targetColumn), columns);
        if (!wrapped.ok) break;
        best = wrapped;
        if (tableFitsAvailableWidth(scintilla, best.lines) || columns <= 1) break;
        const std::size_t step = std::max((std::size_t)1, columns / 8);
        columns = columns > step ? columns - step : 1;
    }
    return best.ok ? best : edit;
}

// ── Word-wrap/auto-fit warning (upstream behaviour, native panel) ────────

static bool standardWordWrapEnabled(HWND scintilla)
{
    if (!scintilla) return false;
    return standardWordWrapEnabledForMode(SendMessage(scintilla, SCI_GETWRAPMODE, 0, 0));
}

@interface MdteModalPanelController : NSObject <NSWindowDelegate>
@property(nonatomic, strong) NSPanel *panel;
@property(nonatomic, strong) NSButton *checkbox;
@property(nonatomic, strong) NSTextField *columnsField;
@property(nonatomic, strong) NSTextField *rowsField;
@property(nonatomic, copy) void (^onExtra)(void);
@end
@implementation MdteModalPanelController
- (void)ok:(id)sender { [NSApp stopModalWithCode:NSModalResponseOK]; }
- (void)cancel:(id)sender { [NSApp stopModalWithCode:NSModalResponseCancel]; }
- (void)extra:(id)sender { if (self.onExtra) self.onExtra(); }
- (void)windowWillClose:(NSNotification *)notification { [NSApp stopModalWithCode:NSModalResponseCancel]; }
@end

static NSPanel *mdteMakePanel(NSString *title, MdteModalPanelController *c)
{
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 440, 180)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    panel.title = title;
    panel.delegate = c;
    c.panel = panel;
    return panel;
}

static void mdteFinishPanel(NSPanel *panel, NSStackView *root)
{
    NSView *content = panel.contentView;
    root.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:root];
    [NSLayoutConstraint activateConstraints:@[
        [root.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
        [root.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [root.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-18],
        [root.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
    ]];
    [panel layoutIfNeeded];
    [panel setContentSize:NSMakeSize(root.fittingSize.width + 36, root.fittingSize.height + 32)];
    [panel center];
}

struct WordWrapAutoFitWarningDialogState { bool dontShowAgain = false; };

static bool promptWordWrapAutoFitWarning(WordWrapAutoFitWarningDialogState &state)
{
    const UiText &text = uiText();
    MdteModalPanelController *c = [MdteModalPanelController new];
    NSPanel *panel = mdteMakePanel(nsText(text.wordWrapAutoFitWarningTitle), c);

    NSTextField *message = [NSTextField wrappingLabelWithString:nsText(text.wordWrapAutoFitWarningMessage)];
    message.preferredMaxLayoutWidth = 400;
    NSButton *check = [NSButton checkboxWithTitle:nsText(text.doNotShowAgain) target:nil action:nil];
    c.checkbox = check;
    NSButton *ok = [NSButton buttonWithTitle:nsText(text.okButton) target:c action:@selector(ok:)];
    ok.keyEquivalent = @"\r";

    NSStackView *buttons = [NSStackView new];
    buttons.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    [buttons addView:ok inGravity:NSStackViewGravityTrailing];

    NSStackView *root = [NSStackView new];
    root.orientation = NSUserInterfaceLayoutOrientationVertical;
    root.alignment = NSLayoutAttributeLeading;
    root.spacing = 12;
    [root addArrangedSubview:message];
    [root addArrangedSubview:check];
    [root addArrangedSubview:buttons];
    [buttons.widthAnchor constraintEqualToAnchor:root.widthAnchor].active = YES;
    mdteFinishPanel(panel, root);

    [NSApp runModalForWindow:panel];
    state.dontShowAgain = check.state == NSControlStateValueOn;
    panel.delegate = nil;
    [panel orderOut:nil];
    return true;
}

static void checkWordWrapAutoFitWarningInternal()
{
    const bool comboActive = g_runtime.autoFormat.autoFitEnabled() && standardWordWrapEnabled(currentScintilla());
    if (!comboActive) {
        g_runtime.wordWrapWarningComboActive = false;
        return;
    }
    if (g_runtime.wordWrapWarningComboActive) return;
    if (!nppData._nppHandle || !NSApp.mainWindow) return;

    g_runtime.wordWrapWarningComboActive = true;
    if (!shouldShowWordWrapAutoFitWarning(g_runtime.autoFormat.autoFitEnabled(), true, wordWrapAutoFitWarningSuppressed()))
        return;

    WordWrapAutoFitWarningDialogState state;
    if (promptWordWrapAutoFitWarning(state) && state.dontShowAgain)
        setWordWrapAutoFitWarningSuppressed(true);
}

// ── Policy wrappers reading the runtime state ────────────────────────────

static bool fitTableToWindowCommandEnabled() { return !g_runtime.autoFormat.autoFitEnabled(); }
static bool alignTableCommandEnabled() { return !g_runtime.autoFormat.autoAlignEnabled(); }
static bool autoAlignTableToggleEnabled() { return !g_runtime.autoFormat.autoFitEnabled(); }

// ── Table actions (upstream runTableAction and friends via the shim) ─────

enum class CaretPlacement { ActionTarget, PreserveCellOffset };

static bool runTableAction(MarkdownTable::Action action, bool quiet,
                           CaretPlacement caretPlacement = CaretPlacement::ActionTarget);
static bool runAutoTableFormatForDocument(MarkdownTable::Action action);

static void rememberCurrentFitToWindowWidth()
{
    HWND scintilla = currentScintilla();
    if (scintilla)
        g_runtime.autoFormat.rememberWidth(editorView(scintilla), currentBufferId(), availableDisplayColumns(scintilla));
}

static bool fitCurrentTableToWindow(bool quiet = true, CaretPlacement caretPlacement = CaretPlacement::ActionTarget)
{
    AutoFormatOperation operation(g_runtime.autoFormat, FormatMode::Fit);
    return operation && runTableAction(MarkdownTable::Action::WrapLongCells, quiet, caretPlacement);
}

static bool autoAlignCurrentTable(bool quiet = true, CaretPlacement caretPlacement = CaretPlacement::ActionTarget)
{
    AutoFormatOperation operation(g_runtime.autoFormat, FormatMode::Align);
    return operation && runTableAction(MarkdownTable::Action::Align, quiet, caretPlacement);
}

static bool executeDocumentAutoFormat(FormatMode mode)
{
    AutoFormatOperation operation(g_runtime.autoFormat, mode);
    if (!operation) return false;
    const bool changed = runAutoTableFormatForDocument(
        mode == FormatMode::Fit ? MarkdownTable::Action::WrapLongCells : MarkdownTable::Action::Align);
    if (mode == FormatMode::Fit)
        rememberCurrentFitToWindowWidth();
    return changed;
}

static void fitToWindowAfterResize(HWND resizedScintilla)
{
    HWND scintilla = currentScintilla();
    const bool active = scintilla && scintilla == resizedScintilla;
    const FormatMode mode = g_runtime.autoFormat.takeResize(editorView(resizedScintilla), currentBufferId(), active,
        active ? availableDisplayColumns(scintilla) : 0, active && selectionEmpty(scintilla));
    if (mode == FormatMode::Fit)
        fitCurrentTableToWindow(true, CaretPlacement::PreserveCellOffset);
}

// Resize debounce: the coordinator schedules, a dispatch_after fires. The
// pending block is cancelled exactly like the Windows KillTimer.
static int gResizeGeneration[2] = {0, 0};

static void cancelFitToWindowResizeTimer(HWND scintilla)
{
    if (!scintilla) return;
    ++gResizeGeneration[(std::size_t)editorView(scintilla)];
    g_runtime.autoFormat.cancelResize(editorView(scintilla));
}

static void cancelFitToWindowResizeTimers()
{
    cancelFitToWindowResizeTimer(nppData._scintillaMainHandle);
    cancelFitToWindowResizeTimer(nppData._scintillaSecondHandle);
}

static void scheduleFitToWindowAfterResize(HWND resizedScintilla)
{
    if (!resizedScintilla || resizedScintilla != currentScintilla()) return;
    const EditorView view = editorView(resizedScintilla);
    if (!g_runtime.autoFormat.scheduleResize(view, currentBufferId())) return;
    const int generation = ++gResizeGeneration[(std::size_t)view];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)fitToWindowResizeDelayMs * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (generation != gResizeGeneration[(std::size_t)view]) return;
        fitToWindowAfterResize(resizedScintilla);
    });
}

static void runAutoTableFormatAfterUpdate(HWND updatedScintilla, bool contentUpdated)
{
    HWND scintilla = currentScintilla();
    const bool active = scintilla && scintilla == updatedScintilla;
    const FormatMode mode = g_runtime.autoFormat.onContentUpdate(editorView(updatedScintilla), currentBufferId(), active,
        contentUpdated, active && selectionEmpty(scintilla));
    if (mode == FormatMode::Fit)
        fitCurrentTableToWindow(true, CaretPlacement::PreserveCellOffset);
    else if (mode == FormatMode::Align)
        autoAlignCurrentTable(true, CaretPlacement::PreserveCellOffset);
}

static void runInitialAutoTableFormatForBuffer(const SCNotification *notification)
{
    const uptr_t activeBuffer = currentBufferId();
    const uptr_t buffer = notification && notification->nmhdr.idFrom ? (uptr_t)notification->nmhdr.idFrom : activeBuffer;
    if (notification && (notification->nmhdr.code == NPPN_FILEOPENED || notification->nmhdr.code == NPPN_BUFFERACTIVATED))
        g_runtime.autoFormat.queueInitial(buffer);
    if (notification && !shouldTryQueuedInitialAutoTableFormatForNotification(notification->nmhdr.code))
        return;
    HWND scintilla = currentScintilla();
    const bool active = scintilla && activeBuffer == buffer;
    const bool hasText = active && !shouldDeferInitialAutoTableFormatForDocumentLength(SendMessage(scintilla, SCI_GETLENGTH, 0, 0));
    const FormatMode mode = g_runtime.autoFormat.takeInitial(editorView(scintilla), buffer, active, hasText, active && selectionEmpty(scintilla));
    executeDocumentAutoFormat(mode);
}

static void runPendingInitialAutoTableFormatForCurrentBuffer()
{
    if (g_runtime.autoFormat.initialPending(currentBufferId()))
        runInitialAutoTableFormatForBuffer(NULL);
}

static void runInitialAutoTableFormatForCurrentBuffer()
{
    g_runtime.autoFormat.queueInitial(currentBufferId());
    runInitialAutoTableFormatForBuffer(NULL);
}

static void handleScintillaUpdateUiInternal(const SCNotification *notification)
{
    if (!notification) return;
    // hwndFrom is a pseudo-handle on this host; the active-editor check uses
    // the routed current handle on both sides, exactly like upstream's
    // comparison of real HWNDs.
    HWND from = currentScintilla();
    const bool contentUpdated = (notification->updated & SC_UPDATE_CONTENT) != 0;
    if (contentUpdated)
        runPendingInitialAutoTableFormatForCurrentBuffer();
    runAutoTableFormatAfterUpdate(from, contentUpdated);
    checkWordWrapAutoFitWarningInternal();
}

static void handleScintillaModifiedInternal(const SCNotification *notification)
{
    if (!notification || !scintillaModificationShouldRunAutoTableFormat(notification->modificationType))
        return;
    runAutoTableFormatAfterUpdate(currentScintilla(), true);
}

// ── runTableAction (upstream logic, Scintilla через the shim) ─────────────

static std::size_t positionForLineColumn(HWND scintilla, std::size_t firstLine, const std::vector<std::string> &replacementLines, const std::string &eol, std::size_t row, std::size_t columnOffset)
{
    return (std::size_t)lineStartPosition(scintilla, firstLine) + offsetForLineColumn(replacementLines, eol, row, columnOffset);
}

static bool oversizedNeighborMayBelongToTable(HWND scintilla, std::size_t line, const std::vector<std::string> &lines, const MarkdownTable::TableRange &range)
{
    if (!startsWithTablePipe(lines[range.firstRow]) || !startsWithTablePipe(lines[range.firstRow + 1]))
        return true; // An optional-leading-pipe table can continue anywhere in the oversized line.
    const Sci_Position start = lineStartPosition(scintilla, line);
    const std::string prefix = getRangeText(scintilla, start, start + 64);
    const std::size_t first = prefix.find_first_not_of(" \t\r\n\f\v");
    // Unknown (long indentation) must not turn an incomplete table into an editable prefix.
    return first == std::string::npos || prefix[first] == '|';
}

static bool runTableAction(MarkdownTable::Action action, bool quiet, CaretPlacement caretPlacement)
{
    HWND scintilla = currentScintilla();
    if (!scintilla || (quiet && SendMessage(scintilla, SCI_GETREADONLY, 0, 0)))
        return false;

    const LRESULT lineCountResult = SendMessage(scintilla, SCI_GETLINECOUNT, 0, 0);
    if (lineCountResult <= 0) return false;
    const std::size_t lineCount = (std::size_t)lineCountResult;

    const LRESULT currentPosResult = SendMessage(scintilla, SCI_GETCURRENTPOS, 0, 0);
    const LRESULT currentLineResult = SendMessage(scintilla, SCI_LINEFROMPOSITION, currentPosResult, 0);
    if (currentLineResult < 0) return false;

    std::size_t currentLine = (std::size_t)currentLineResult;
    if (currentLine >= lineCount) currentLine = lineCount - 1;

    const Sci_Position currentLineStart = lineStartPosition(scintilla, currentLine);
    const Sci_Position currentLineEnd = lineEndPosition(scintilla, currentLine);
    if (quiet && currentLineEnd - currentLineStart > automaticTableByteLimit)
        return false;
    const std::string currentLineText = getLineText(scintilla, currentLine);
    if (!MarkdownTable::isPotentialTableLine(currentLineText)) {
        if (!quiet) showMessage(uiText().putCaretInsideTable);
        return false;
    }

    std::size_t potentialFirstLine = currentLine;
    bool truncatedBefore = false;
    bool oversizedBefore = false;
    while (potentialFirstLine > 0) {
        if (quiet && lineEndPosition(scintilla, potentialFirstLine - 1) - lineStartPosition(scintilla, potentialFirstLine - 1) > automaticTableByteLimit) {
            oversizedBefore = true;
            break;
        }
        if (!MarkdownTable::isPotentialTableLine(getLineText(scintilla, potentialFirstLine - 1)))
            break;
        if (quiet && (currentLine - potentialFirstLine + 1 >= automaticTableLineLimit ||
            currentLineEnd - lineStartPosition(scintilla, potentialFirstLine - 1) > automaticTableByteLimit)) {
            --potentialFirstLine;
            truncatedBefore = true;
            break;
        }
        --potentialFirstLine;
    }

    std::size_t potentialLastLine = currentLine;
    bool oversizedAfter = false;
    while (potentialLastLine + 1 < lineCount) {
        if (quiet && lineEndPosition(scintilla, potentialLastLine + 1) - lineStartPosition(scintilla, potentialLastLine + 1) > automaticTableByteLimit) {
            oversizedAfter = true;
            break;
        }
        if (!MarkdownTable::isPotentialTableLine(getLineText(scintilla, potentialLastLine + 1)))
            break;
        if (quiet && (potentialLastLine - currentLine + 1 >= automaticTableLineLimit ||
            lineEndPosition(scintilla, potentialLastLine + 1) - currentLineStart > automaticTableByteLimit)) {
            // Keep one lookahead row so the core can distinguish a table continuation
            // from pipe-containing prose before applying limits to the actual table.
            ++potentialLastLine;
            break;
        }
        ++potentialLastLine;
    }

    std::vector<std::string> candidateLines;
    for (std::size_t i = potentialFirstLine; i <= potentialLastLine; ++i)
        candidateLines.push_back(getLineText(scintilla, i));

    const MarkdownTable::TableRange tableRange = MarkdownTable::findTableRange(candidateLines, coreIndex(currentLine - potentialFirstLine));
    if (quiet && truncatedBefore && tableRange.found && tableRange.firstRow == 0)
        return false;
    if (!tableRange.found) {
        if (!quiet) showMessage(uiText().couldNotEditTable);
        return false;
    }

    const std::size_t firstLine = potentialFirstLine + tableRange.firstRow;
    const std::size_t lastLine = potentialFirstLine + tableRange.lastRow;
    if (quiet && ((oversizedBefore && tableRange.firstRow == 0 &&
        oversizedNeighborMayBelongToTable(scintilla, potentialFirstLine - 1, candidateLines, tableRange)) ||
        (oversizedAfter && tableRange.lastRow + 1 == candidateLines.size() &&
        oversizedNeighborMayBelongToTable(scintilla, potentialLastLine + 1, candidateLines, tableRange))))
        return false;
    if (quiet && (lastLine - firstLine + 1 > automaticTableLineLimit ||
        lineEndPosition(scintilla, lastLine) - lineStartPosition(scintilla, firstLine) > automaticTableByteLimit))
        return false;
    std::vector<std::string> tableLines;
    for (std::size_t i = tableRange.firstRow; i <= tableRange.lastRow; ++i)
        tableLines.push_back(candidateLines[i]);
    if (quiet && !automaticTableWorkAllowed(tableLines))
        return false;

    const std::size_t row = currentLine - firstLine;
    const std::size_t byteColumn = (std::size_t)std::max((LRESULT)0, currentPosResult - (LRESULT)currentLineStart);
    const std::size_t column = MarkdownTable::columnFromCursor(currentLineText, byteColumn);
    const CellCaretSnapshot preservedCaret = caretPlacement == CaretPlacement::PreserveCellOffset
        ? captureLogicalCellCaret(tableLines, row, column, byteColumn)
        : CellCaretSnapshot();
    const MarkdownTable::Action coreAction = coreActionForPluginAction(action);
    MarkdownTable::EditResult edit = MarkdownTable::apply(tableLines, coreIndex(row), coreIndex(column), coreAction);
    if (!edit.ok) {
        if (!quiet) showMessage(uiText().couldNotEditTable);
        return false;
    }
    if (shouldFitToWindowAfterAction(action))
        edit = applyWrappedToVisibleWidth(scintilla, edit);
    if (caretPlacement == CaretPlacement::PreserveCellOffset && preservedCaret.valid)
        ensureTrailingCellCaretSpaces(edit.lines, preservedCaret);
    const std::string eol = chooseEolFromDocument(scintilla, firstLine, lastLine, lineCount);
    const std::string replacement = joinLines(edit.lines, eol);
    std::size_t targetRow = edit.targetRow;
    std::size_t targetColumnOffset = edit.targetColumnOffset;
    if (caretPlacement == CaretPlacement::PreserveCellOffset && preservedCaret.valid) {
        const CellCaretPosition preservedPosition = cellCaretPositionInLines(edit.lines, preservedCaret);
        if (preservedPosition.found) {
            targetRow = preservedPosition.row;
            targetColumnOffset = preservedPosition.columnOffset;
        }
    }
    const std::size_t targetPosition = positionForLineColumn(scintilla, firstLine, edit.lines, eol, targetRow, targetColumnOffset);
    const Sci_Position replaceStart = lineStartPosition(scintilla, firstLine);
    const Sci_Position replaceEnd = lineEndPosition(scintilla, lastLine);
    const std::string source = getRangeText(scintilla, replaceStart, replaceEnd);
    if (source == replacement) {
        if (shouldMoveCaretToTarget(currentPosResult, targetPosition))
            SendMessage(scintilla, SCI_GOTOPOS, targetPosition, 0);
        return true;
    }
    if (SendMessage(scintilla, SCI_GETREADONLY, 0, 0))
        return false;

    ScintillaUndoAction undo(scintilla);
    PluginEditGuard pluginEdit;
    SendMessage(scintilla, SCI_SETTARGETRANGE, replaceStart, replaceEnd);
    SendMessage(scintilla, SCI_REPLACETARGET, replacement.size(), (LPARAM)replacement.c_str());
    SendMessage(scintilla, SCI_GOTOPOS, targetPosition, 0);
    return true;
}

// ── Whole-document automatic formatting ──────────────────────────────────

static bool collectDocumentTableReplacement(HWND scintilla, const std::vector<std::string> &documentLines, std::size_t lineCount, MarkdownTable::Action action, const DocumentTableRange &range, DocumentTableReplacement &replacement)
{
    if (range.firstLine >= documentLines.size() || range.lastLine >= documentLines.size() || range.firstLine > range.lastLine)
        return false;

    std::vector<std::string> tableLines;
    for (std::size_t i = range.firstLine; i <= range.lastLine; ++i)
        tableLines.push_back(documentLines[i]);
    if (!automaticTableWorkAllowed(tableLines))
        return false;

    MarkdownTable::EditResult edit = MarkdownTable::apply(tableLines, 0, 0, coreActionForPluginAction(action));
    if (!edit.ok) return false;
    if (shouldFitToWindowAfterAction(action))
        edit = applyWrappedToVisibleWidth(scintilla, edit);
    if (!edit.ok) return false;

    const std::string eol = chooseEolFromDocument(scintilla, range.firstLine, range.lastLine, lineCount);
    const std::string source = joinLines(tableLines, eol);
    const std::string target = joinLines(edit.lines, eol);
    if (source == target) return false;

    replacement.firstLine = range.firstLine;
    replacement.lastLine = range.lastLine;
    replacement.text = target;
    return true;
}

static bool runAutoTableFormatForDocument(MarkdownTable::Action action)
{
    HWND scintilla = currentScintilla();
    if (!scintilla || SendMessage(scintilla, SCI_GETREADONLY, 0, 0))
        return false;
    const LRESULT textLength = SendMessage(scintilla, SCI_GETLENGTH, 0, 0);
    if (textLength <= 0 || textLength > automaticDocumentByteLimit)
        return false;

    const LRESULT lineCountResult = SendMessage(scintilla, SCI_GETLINECOUNT, 0, 0);
    if (lineCountResult <= 0 || lineCountResult > automaticDocumentLineLimit)
        return false;
    const std::size_t lineCount = (std::size_t)lineCountResult;
    const std::vector<std::string> documentLines = readDocumentLines(scintilla, lineCount);
    const std::vector<DocumentTableRange> ranges = findDocumentTableRanges(documentLines);
    if (ranges.empty()) return false;

    std::vector<DocumentTableReplacement> replacements;
    std::size_t replacementBytes = 0;
    for (std::size_t i = 0; i < ranges.size(); ++i) {
        if (ranges[i].lastLine - ranges[i].firstLine + 1 > automaticTableLineLimit ||
            lineEndPosition(scintilla, ranges[i].lastLine) - lineStartPosition(scintilla, ranges[i].firstLine) > automaticTableByteLimit)
            continue;
        DocumentTableReplacement replacement;
        if (collectDocumentTableReplacement(scintilla, documentLines, lineCount, action, ranges[i], replacement)) {
            if (replacement.text.size() > automaticDocumentOutputByteLimit - replacementBytes)
                return false;
            replacementBytes += replacement.text.size();
            replacements.push_back(replacement);
        }
    }
    if (replacements.empty()) return false;

    const LRESULT currentPosResult = SendMessage(scintilla, SCI_GETCURRENTPOS, 0, 0);
    ScintillaUndoAction undo(scintilla);
    PluginEditGuard pluginEdit;
    for (std::size_t i = replacements.size(); i > 0; --i) {
        const DocumentTableReplacement &replacement = replacements[i - 1];
        SendMessage(scintilla, SCI_SETTARGETRANGE,
                    lineStartPosition(scintilla, replacement.firstLine),
                    lineEndPosition(scintilla, replacement.lastLine));
        SendMessage(scintilla, SCI_REPLACETARGET, replacement.text.size(), (LPARAM)replacement.text.c_str());
    }

    if (currentPosResult >= 0) {
        const LRESULT lengthResult = SendMessage(scintilla, SCI_GETLENGTH, 0, 0);
        const Sci_Position targetPosition = (Sci_Position)std::min(currentPosResult, std::max((LRESULT)0, lengthResult));
        SendMessage(scintilla, SCI_GOTOPOS, targetPosition, 0);
    }
    return true;
}

// ── CSV/TSV conversion and table insertion ───────────────────────────────

static bool findCurrentDelimitedBlock(HWND scintilla, Sci_Position currentPos, Sci_Position &start, Sci_Position &end)
{
    const LRESULT lineCountResult = SendMessage(scintilla, SCI_GETLINECOUNT, 0, 0);
    if (lineCountResult <= 0) return false;

    const std::size_t lineCount = (std::size_t)lineCountResult;
    LRESULT currentLineResult = SendMessage(scintilla, SCI_LINEFROMPOSITION, safeLinePosition(scintilla, currentPos), 0);
    if (currentLineResult < 0) return false;

    std::size_t currentLine = (std::size_t)currentLineResult;
    if (currentLine >= lineCount) currentLine = lineCount - 1;
    if (!isDelimitedLine(getLineText(scintilla, currentLine)))
        return false;

    std::size_t firstLine = currentLine;
    while (firstLine > 0 && isDelimitedLine(getLineText(scintilla, firstLine - 1)))
        --firstLine;

    std::size_t lastLine = currentLine;
    while (lastLine + 1 < lineCount && isDelimitedLine(getLineText(scintilla, lastLine + 1)))
        ++lastLine;

    if (firstLine == lastLine) return false;

    start = lineStartPosition(scintilla, firstLine);
    end = lineEndPosition(scintilla, lastLine);
    return true;
}

static void replaceRangeWithEdit(HWND scintilla, Sci_Position start, Sci_Position end, const std::string &source, const MarkdownTable::EditResult &edit)
{
    const std::string eol = chooseEol(source, currentEol(scintilla));
    const std::string replacement = delimitedReplacementText(source, edit, eol);
    const std::size_t targetOffset = offsetForLineColumn(edit.lines, eol, edit.targetRow, edit.targetColumnOffset);

    ScintillaUndoAction undo(scintilla);
    PluginEditGuard pluginEdit;
    SendMessage(scintilla, SCI_SETTARGETRANGE, start, end);
    SendMessage(scintilla, SCI_REPLACETARGET, replacement.size(), (LPARAM)replacement.c_str());
    SendMessage(scintilla, SCI_GOTOPOS, start + (Sci_Position)targetOffset, 0);
}

struct InsertText
{
    std::string text;
    std::size_t caretDelta = 0;
};

static InsertText tableInsertText(HWND scintilla, Sci_Position start, Sci_Position end, const std::string &table, const std::string &eol)
{
    InsertText insertText;
    if (start > 0 && !isLineStart(scintilla, start)) {
        insertText.text += eol;
        insertText.caretDelta += eol.size();
    }
    insertText.text += table;
    if (end < documentLength(scintilla) && !isLineEnd(scintilla, end))
        insertText.text += eol;
    return insertText;
}

static void replaceSelectionWithInsertedTable(HWND scintilla, const MarkdownTable::EditResult &edit)
{
    const LRESULT selectionStartResult = SendMessage(scintilla, SCI_GETSELECTIONSTART, 0, 0);
    const LRESULT selectionEndResult = SendMessage(scintilla, SCI_GETSELECTIONEND, 0, 0);
    if (selectionStartResult < 0 || selectionEndResult < 0) return;

    const Sci_Position selectionStart = (Sci_Position)std::min(selectionStartResult, selectionEndResult);
    const Sci_Position selectionEnd = (Sci_Position)std::max(selectionStartResult, selectionEndResult);
    const std::string eol = chooseEolForInsertion(scintilla, selectionStart, selectionEnd);
    const std::string table = joinLines(edit.lines, eol);
    const InsertText insertText = tableInsertText(scintilla, selectionStart, selectionEnd, table, eol);
    const std::size_t targetOffset = insertText.caretDelta + offsetForLineColumn(edit.lines, eol, edit.targetRow, edit.targetColumnOffset);

    ScintillaUndoAction undo(scintilla);
    PluginEditGuard pluginEdit;
    SendMessage(scintilla, SCI_REPLACESEL, 0, (LPARAM)insertText.text.c_str());
    SendMessage(scintilla, SCI_GOTOPOS, selectionStart + (Sci_Position)targetOffset, 0);
}

static bool runConvertDelimitedSelection()
{
    HWND scintilla = currentScintilla();
    if (!scintilla) return false;

    LRESULT selectionStartResult = SendMessage(scintilla, SCI_GETSELECTIONSTART, 0, 0);
    LRESULT selectionEndResult = SendMessage(scintilla, SCI_GETSELECTIONEND, 0, 0);
    if (selectionStartResult < 0 || selectionEndResult < 0) return false;

    Sci_Position rangeStart = (Sci_Position)std::min(selectionStartResult, selectionEndResult);
    Sci_Position rangeEnd = (Sci_Position)std::max(selectionStartResult, selectionEndResult);
    std::string source;
    if (rangeStart == rangeEnd) {
        const LRESULT currentPosResult = SendMessage(scintilla, SCI_GETCURRENTPOS, 0, 0);
        if (currentPosResult < 0 || !findCurrentDelimitedBlock(scintilla, (Sci_Position)currentPosResult, rangeStart, rangeEnd)) {
            showMessage(uiText().selectCsvTsv);
            return false;
        }
        source = getRangeText(scintilla, rangeStart, rangeEnd);
    } else {
        source = getSelectedText(scintilla);
    }

    MarkdownTable::EditResult edit = MarkdownTable::convertDelimitedToTable(source);
    if (!edit.ok) {
        showMessage(uiText().couldNotConvertCsvTsv);
        return false;
    }

    replaceRangeWithEdit(scintilla, rangeStart, rangeEnd, source, edit);
    return true;
}

struct TableSizeDialogState
{
    std::size_t columns = 3;
    std::size_t dataRows = 3;
    bool accepted = false;
};

static bool promptTableSize(TableSizeDialogState &state)
{
    const UiText &text = uiText();
    MdteModalPanelController *c = [MdteModalPanelController new];
    NSPanel *panel = mdteMakePanel(nsText(text.tableSizeTitle), c);

    NSTextField *columnsLabel = [NSTextField labelWithString:nsText(text.tableSizeColumnsLabel)];
    NSTextField *rowsLabel = [NSTextField labelWithString:nsText(text.tableSizeRowsLabel)];
    NSTextField *columnsField = [NSTextField textFieldWithString:
        [NSString stringWithFormat:@"%zu", state.columns]];
    NSTextField *rowsField = [NSTextField textFieldWithString:
        [NSString stringWithFormat:@"%zu", state.dataRows]];
    columnsField.alignment = NSTextAlignmentRight;
    rowsField.alignment = NSTextAlignmentRight;
    c.columnsField = columnsField;
    c.rowsField = rowsField;

    NSGridView *grid = [NSGridView gridViewWithViews:@[
        @[columnsLabel, columnsField],
        @[rowsLabel, rowsField],
    ]];
    grid.rowSpacing = 8;
    grid.columnSpacing = 10;
    [[grid columnAtIndex:1] setWidth:120];

    NSButton *cancel = [NSButton buttonWithTitle:nsText(text.cancelButton) target:c action:@selector(cancel:)];
    NSButton *ok = [NSButton buttonWithTitle:nsText(text.okButton) target:c action:@selector(ok:)];
    ok.keyEquivalent = @"\r";
    cancel.keyEquivalent = @"\033";

    NSStackView *buttons = [NSStackView new];
    buttons.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    [buttons addView:cancel inGravity:NSStackViewGravityTrailing];
    [buttons addView:ok inGravity:NSStackViewGravityTrailing];

    NSStackView *root = [NSStackView new];
    root.orientation = NSUserInterfaceLayoutOrientationVertical;
    root.alignment = NSLayoutAttributeLeading;
    root.spacing = 14;
    [root addArrangedSubview:grid];
    [root addArrangedSubview:buttons];
    [buttons.widthAnchor constraintEqualToAnchor:root.widthAnchor].active = YES;
    mdteFinishPanel(panel, root);
    [panel makeFirstResponder:columnsField];

    for (;;) {
        const NSModalResponse response = [NSApp runModalForWindow:panel];
        if (response != NSModalResponseOK) break;
        const long long columns = columnsField.stringValue.longLongValue;
        const long long dataRows = rowsField.stringValue.longLongValue;
        const bool columnsOk = columns >= 1 && columns <= (long long)tableSizeMaxColumns &&
            [columnsField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length > 0;
        const bool rowsOk = dataRows >= 0 && dataRows <= (long long)tableSizeMaxRows &&
            [rowsField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length > 0;
        if (!columnsOk || !rowsOk) {
            NSAlert *alert = [[NSAlert alloc] init];
            alert.alertStyle = NSAlertStyleWarning;
            alert.messageText = nsText(uiText().pluginMenuName);
            alert.informativeText = nsText(uiText().tableSizeRangeError);
            [alert runModal];
            continue;
        }
        state.columns = (std::size_t)columns;
        state.dataRows = (std::size_t)dataRows;
        state.accepted = true;
        break;
    }
    panel.delegate = nil;
    [panel orderOut:nil];
    return state.accepted;
}

static bool runInsertTable()
{
    HWND scintilla = currentScintilla();
    if (!scintilla) return false;

    TableSizeDialogState state;
    if (!promptTableSize(state)) return false;

    MarkdownTable::EditResult edit = MarkdownTable::createTable(coreIndex(state.columns), coreIndex(state.dataRows));
    if (!edit.ok) return false;

    replaceSelectionWithInsertedTable(scintilla, edit);
    return true;
}

// ── Menu checkmarks (the host has no plugin menu-grey API; commands gate
//    themselves, same as the upstream policy functions) ───────────────────

static void refreshAutoFitTableUi()
{
    if (!nppData._nppHandle || funcItem[autoFitTableCommandIndex]._cmdID == 0) return;
    npp(NPPM_SETMENUITEMCHECK, (WPARAM)funcItem[autoFitTableCommandIndex]._cmdID,
        g_runtime.autoFormat.autoFitEnabled() ? 1 : 0);
}

static void refreshAutoAlignTableUi()
{
    if (!nppData._nppHandle || funcItem[autoAlignTableCommandIndex]._cmdID == 0) return;
    npp(NPPM_SETMENUITEMCHECK, (WPARAM)funcItem[autoAlignTableCommandIndex]._cmdID,
        g_runtime.autoFormat.autoAlignEnabled() ? 1 : 0);
}

// ── Toolbar icons (four buttons, like upstream; PNGs from the pixel art) ──

// All twenty commands have upstream icon art; which ones become toolbar
// buttons is the user's choice ([Toolbar] in the INI). The defaults are the
// four buttons the Windows build registers (upstream issue #11).
struct ToolbarButtonSpec
{
    std::size_t command;
    const char *iniKey;
    const char *hint;
    bool defaultOn;
};
static const ToolbarButtonSpec kToolbarButtons[commandCount] = {
    { alignCommandIndex,              "Align",            "mdte-align.png",              true },
    { autoAlignTableCommandIndex,     "AutoAlign",        "mdte-auto-align.png",         true },
    { wrapLongCellsCommandIndex,      "FitWidth",         "mdte-fit-width.png",          true },
    { autoFitTableCommandIndex,       "AutoFitWidth",     "mdte-auto-fit-width.png",     true },
    { nextCellCommandIndex,           "NextCell",         "mdte-next-cell.png",          false },
    { previousCellCommandIndex,       "PreviousCell",     "mdte-previous-cell.png",      false },
    { insertRowCommandIndex,          "InsertRow",        "mdte-insert-row.png",         false },
    { deleteRowCommandIndex,          "DeleteRow",        "mdte-delete-row.png",         false },
    { insertColumnCommandIndex,       "InsertColumn",     "mdte-insert-column.png",      false },
    { deleteColumnCommandIndex,       "DeleteColumn",     "mdte-delete-column.png",      false },
    { narrowColumnCommandIndex,       "NarrowColumn",     "mdte-narrow-column.png",      false },
    { widenColumnCommandIndex,        "WidenColumn",      "mdte-widen-column.png",       false },
    { moveRowUpCommandIndex,          "MoveRowUp",        "mdte-move-row-up.png",        false },
    { moveRowDownCommandIndex,        "MoveRowDown",      "mdte-move-row-down.png",      false },
    { moveColumnLeftCommandIndex,     "MoveColumnLeft",   "mdte-move-column-left.png",   false },
    { moveColumnRightCommandIndex,    "MoveColumnRight",  "mdte-move-column-right.png",  false },
    { sortRowsAscendingCommandIndex,  "SortAscending",    "mdte-sort-ascending.png",     false },
    { sortRowsDescendingCommandIndex, "SortDescending",   "mdte-sort-descending.png",    false },
    { convertCsvTsvCommandIndex,      "ConvertCsvTsv",    "mdte-convert-delimited.png",  false },
    { insertTableCommandIndex,        "InsertTable",      "mdte-insert-table.png",       false },
};

static bool gToolbarButtonEnabled[commandCount];
static bool gToolbarButtonRegistered[commandCount];

static void loadToolbarButtonPrefs()
{
    const std::wstring path = pluginConfigFilePath();
    for (std::size_t i = 0; i < commandCount; ++i)
        gToolbarButtonEnabled[kToolbarButtons[i].command] =
            g_runtime.settings.toolbarButtonEnabled(path, kToolbarButtons[i].iniKey, kToolbarButtons[i].defaultOn);
}

static bool saveToolbarButtonPrefs()
{
    std::vector<std::pair<std::string, bool>> values;
    values.reserve(commandCount);
    for (std::size_t i = 0; i < commandCount; ++i)
        values.push_back({ kToolbarButtons[i].iniKey, gToolbarButtonEnabled[kToolbarButtons[i].command] });
    return g_runtime.settings.setToolbarButtons(pluginConfigFilePath(), values);
}

static void registerToolbarIcons()
{
    if (!nppData._nppHandle) return;
    refreshUiLanguageState();
    for (const auto &button : kToolbarButtons) {
        if (!gToolbarButtonEnabled[button.command]) continue;
        if (gToolbarButtonRegistered[button.command]) continue;
        if (funcItem[button.command]._cmdID == 0) continue;
        npp(NPPM_ADDTOOLBARICON_FORDARKMODE, (WPARAM)funcItem[button.command]._cmdID, (LPARAM)button.hint);
        gToolbarButtonRegistered[button.command] = true;
    }
    refreshAutoFitTableUi();
    refreshAutoAlignTableUi();
}

// ── "Toolbar buttons..." chooser (ComparePlus pattern, port addition) ─────

static void showToolbarButtonChooser()
{
    MdteModalPanelController *c = [MdteModalPanelController new];
    NSPanel *panel = mdteMakePanel(@"Toolbar buttons", c);

    NSMutableArray<NSButton *> *boxes = [NSMutableArray array];
    NSStackView *left = [NSStackView new];
    NSStackView *right = [NSStackView new];
    for (NSStackView *column in @[left, right]) {
        column.orientation = NSUserInterfaceLayoutOrientationVertical;
        column.alignment = NSLayoutAttributeLeading;
        column.spacing = 6;
    }
    for (std::size_t i = 0; i < commandCount; ++i) {
        NSButton *box = [NSButton checkboxWithTitle:nsText(g_runtime.localization.commandText(kToolbarButtons[i].command))
                                             target:nil action:nil];
        box.state = gToolbarButtonEnabled[kToolbarButtons[i].command] ? NSControlStateValueOn : NSControlStateValueOff;
        [boxes addObject:box];
        [(i < commandCount / 2 ? left : right) addArrangedSubview:box];
    }

    NSStackView *columns = [NSStackView new];
    columns.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    columns.alignment = NSLayoutAttributeTop;
    columns.spacing = 24;
    [columns addArrangedSubview:left];
    [columns addArrangedSubview:right];

    NSTextField *note = [NSTextField wrappingLabelWithString:
        @"Removing a button takes effect after Nextpad++ restarts."];
    note.textColor = [NSColor secondaryLabelColor];
    note.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];
    note.preferredMaxLayoutWidth = 460;

    NSButton *defaults = [NSButton buttonWithTitle:@"Restore Defaults" target:c action:@selector(extra:)];
    NSButton *cancel = [NSButton buttonWithTitle:nsText(uiText().cancelButton) target:c action:@selector(cancel:)];
    NSButton *ok = [NSButton buttonWithTitle:nsText(uiText().okButton) target:c action:@selector(ok:)];
    ok.keyEquivalent = @"\r";
    cancel.keyEquivalent = @"\033";
    c.onExtra = ^{
        for (std::size_t i = 0; i < commandCount; ++i)
            boxes[i].state = kToolbarButtons[i].defaultOn ? NSControlStateValueOn : NSControlStateValueOff;
    };

    NSStackView *buttons = [NSStackView new];
    buttons.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    [buttons addView:defaults inGravity:NSStackViewGravityLeading];
    [buttons addView:cancel inGravity:NSStackViewGravityTrailing];
    [buttons addView:ok inGravity:NSStackViewGravityTrailing];

    NSStackView *root = [NSStackView new];
    root.orientation = NSUserInterfaceLayoutOrientationVertical;
    root.alignment = NSLayoutAttributeLeading;
    root.spacing = 12;
    [root addArrangedSubview:columns];
    [root addArrangedSubview:note];
    [root addArrangedSubview:buttons];
    [buttons.widthAnchor constraintEqualToAnchor:root.widthAnchor].active = YES;
    mdteFinishPanel(panel, root);

    const NSModalResponse response = [NSApp runModalForWindow:panel];
    panel.delegate = nil;
    [panel orderOut:nil];
    if (response != NSModalResponseOK) return;

    for (std::size_t i = 0; i < commandCount; ++i)
        gToolbarButtonEnabled[kToolbarButtons[i].command] = boxes[i].state == NSControlStateValueOn;
    saveToolbarButtonPrefs();
    registerToolbarIcons(); // newly enabled buttons appear right away
}

// ── Resize and Enter-key hooks (replace the Win32 subclasses) ─────────────

static id gResizeObserver = nil;
static id gKeyMonitor = nil;
static NSTimer *gWidthPollTimer = nil;

static void restoreEnterColumn(HWND scintilla, std::size_t column)
{
    if (!scintilla) return;
    const LRESULT currentPos = SendMessage(scintilla, SCI_GETCURRENTPOS, 0, 0);
    if (currentPos < 0) return;
    const LRESULT line = SendMessage(scintilla, SCI_LINEFROMPOSITION, currentPos, 0);
    if (line < 0) return;
    const LRESULT target = SendMessage(scintilla, SCI_FINDCOLUMN, line, column);
    if (target >= 0 && target != currentPos)
        SendMessage(scintilla, SCI_GOTOPOS, target, 0);
}

static bool captureEnterColumnToPreserve(HWND scintilla, std::size_t &column)
{
    if (!scintilla || scintilla != currentScintilla() || !selectionEmpty(scintilla))
        return false;
    const LRESULT currentPos = SendMessage(scintilla, SCI_GETCURRENTPOS, 0, 0);
    if (currentPos < 0) return false;
    const LRESULT line = SendMessage(scintilla, SCI_LINEFROMPOSITION, currentPos, 0);
    if (line < 0) return false;
    if (lineEndPosition(scintilla, (std::size_t)line) - lineStartPosition(scintilla, (std::size_t)line) > automaticTableByteLimit)
        return false;
    const bool tableLine = MarkdownTable::isPotentialTableLine(getLineText(scintilla, (std::size_t)line));
    if (!shouldPreserveEnterColumn(true, true, tableLine, WM_KEYDOWN, VK_RETURN))
        return false;
    const LRESULT currentColumn = SendMessage(scintilla, SCI_GETCOLUMN, currentPos, 0);
    if (currentColumn < 0) return false;
    column = (std::size_t)currentColumn;
    return true;
}

static void installFitToWindowResizeHooksInternal()
{
    if (!gResizeObserver) {
        // The window-resize signal the Windows build gets from its subclasses.
        gResizeObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:NSWindowDidResizeNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            if ([note.object isKindOfClass:[NSWindow class]] && [NSApp.windows containsObject:note.object])
                scheduleFitToWindowAfterResize(currentScintilla());
        }];
    }
    if (!gWidthPollTimer) {
        // Splitter drags and zoom change the text width without a window
        // resize; a slow poll catches both (the coordinator ignores repeats).
        gWidthPollTimer = [NSTimer timerWithTimeInterval:0.4 repeats:YES block:^(NSTimer *) {
            if (!g_runtime.autoFormat.autoFitEnabled() || g_runtime.autoFormat.fitInProgress())
                return;
            HWND scintilla = currentScintilla();
            if (!scintilla || !selectionEmpty(scintilla)) return;
            scheduleFitToWindowAfterResize(scintilla);
        }];
        [[NSRunLoop mainRunLoop] addTimer:gWidthPollTimer forMode:NSRunLoopCommonModes];
    }
    if (!gKeyMonitor) {
        // The upstream VK_RETURN capture/restore pair around the key's default
        // processing, so Enter inside a table keeps the caret's display column
        // when an automatic align reflows the table.
        gKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                            handler:^NSEvent *(NSEvent *event) {
            if (event.keyCode != 36 && event.keyCode != 76) return event; // Return / keypad Enter
            if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl |
                                       NSEventModifierFlagOption)) return event;
            Class cls = NSClassFromString(@"SCIContentView");
            if (!cls || ![event.window.firstResponder isKindOfClass:cls]) return event;
            HWND scintilla = currentScintilla();
            std::size_t column = 0;
            if (captureEnterColumnToPreserve(scintilla, column)) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    restoreEnterColumn(scintilla, column);
                });
            }
            return event;
        }];
    }
    rememberCurrentFitToWindowWidth();
}

static void removeFitToWindowResizeHooksInternal()
{
    cancelFitToWindowResizeTimers();
    if (gResizeObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:gResizeObserver];
        gResizeObserver = nil;
    }
    if (gWidthPollTimer) {
        [gWidthPollTimer invalidate];
        gWidthPollTimer = nil;
    }
    if (gKeyMonitor) {
        [NSEvent removeMonitor:gKeyMonitor];
        gKeyMonitor = nil;
    }
}

// ── Commands ─────────────────────────────────────────────────────────────

static void alignTable()
{
    if (!alignTableCommandEnabled()) return;
    runTableAction(MarkdownTable::Action::Align, false);
}

static void nextCell() { runTableAction(MarkdownTable::Action::NextCell, false); }
static void previousCell() { runTableAction(MarkdownTable::Action::PreviousCell, false); }
static void insertRowBelow() { runTableAction(MarkdownTable::Action::InsertRowBelow, false); }
static void deleteRow() { runTableAction(MarkdownTable::Action::DeleteRow, false); }
static void insertColumnRight() { runTableAction(MarkdownTable::Action::InsertColumnRight, false); }
static void deleteColumn() { runTableAction(MarkdownTable::Action::DeleteColumn, false); }
static void narrowColumn() { runTableAction(MarkdownTable::Action::NarrowColumn, false); }
static void widenColumn() { runTableAction(MarkdownTable::Action::WidenColumn, false); }
static void moveRowUp() { runTableAction(MarkdownTable::Action::MoveRowUp, false); }
static void moveRowDown() { runTableAction(MarkdownTable::Action::MoveRowDown, false); }
static void moveColumnLeft() { runTableAction(MarkdownTable::Action::MoveColumnLeft, false); }
static void moveColumnRight() { runTableAction(MarkdownTable::Action::MoveColumnRight, false); }
static void sortRowsAscending() { runTableAction(MarkdownTable::Action::SortRowsAscending, false); }
static void sortRowsDescending() { runTableAction(MarkdownTable::Action::SortRowsDescending, false); }
static void convertCsvTsvSelectionToTable() { runConvertDelimitedSelection(); }
static void insertTable() { runInsertTable(); }

static void wrapLongCells()
{
    if (!fitTableToWindowCommandEnabled()) return;
    fitCurrentTableToWindow(false);
}

static void toggleAutoFitTable()
{
    const bool enabling = !g_runtime.autoFormat.autoFitEnabled();
    if (enabling)
        fitCurrentTableToWindow(true);
    g_runtime.autoFormat.setAutoFitEnabled(enabling);
    if (enabling)
        rememberCurrentFitToWindowWidth();
    else {
        cancelFitToWindowResizeTimers();
        g_runtime.wordWrapWarningComboActive = false;
    }
    refreshAutoFitTableUi();
    refreshAutoAlignTableUi();
    saveAutoFormatSettings();
    if (enabling)
        checkWordWrapAutoFitWarningInternal();
}

static void toggleAutoAlignTable()
{
    if (!autoAlignTableToggleEnabled()) return;
    const bool enabling = !g_runtime.autoFormat.autoAlignEnabled();
    if (enabling)
        autoAlignCurrentTable(true);
    g_runtime.autoFormat.setAutoAlignEnabled(enabling);
    refreshAutoAlignTableUi();
    saveAutoFormatSettings();
}

// ── Plugin skeleton ──────────────────────────────────────────────────────

static bool setCommand(std::size_t index, const wchar_t *cmdName, PFUNCPLUGINCMD pFunc, ShortcutKey *sk, bool check0nInit)
{
    if (index >= commandCount || !pFunc) return false;
    copyMenuName(funcItem[index]._itemName, narrow(cmdName));
    funcItem[index]._pFunc = pFunc;
    funcItem[index]._init2Check = check0nInit;
    funcItem[index]._pShKey = sk;
    return true;
}

// Ctrl+Alt+Shift chords on the same keys as Windows; the punctuation keys
// use ASCII character codes (this host's key mapping has no VK_OEM table).
static ShortcutKey g_alignShortcut = { true, true, true, false, '1' };
static ShortcutKey g_nextCellShortcut = { true, true, true, false, '2' };
static ShortcutKey g_previousCellShortcut = { true, true, true, false, '3' };
static ShortcutKey g_insertRowShortcut = { true, true, true, false, '4' };
static ShortcutKey g_deleteRowShortcut = { true, true, true, false, '5' };
static ShortcutKey g_insertColumnShortcut = { true, true, true, false, '6' };
static ShortcutKey g_deleteColumnShortcut = { true, true, true, false, '7' };
static ShortcutKey g_narrowColumnShortcut = { true, true, true, false, ',' };
static ShortcutKey g_widenColumnShortcut = { true, true, true, false, '.' };
static ShortcutKey g_moveRowUpShortcut = { true, true, true, false, '8' };
static ShortcutKey g_moveRowDownShortcut = { true, true, true, false, '9' };
static ShortcutKey g_moveColumnLeftShortcut = { true, true, true, false, '[' };
static ShortcutKey g_moveColumnRightShortcut = { true, true, true, false, ']' };
static ShortcutKey g_sortRowsAscendingShortcut = { true, true, true, false, '=' };
static ShortcutKey g_sortRowsDescendingShortcut = { true, true, true, false, '-' };
static ShortcutKey g_convertCsvTsvShortcut = { true, true, true, false, '0' };
static ShortcutKey g_insertTableShortcut = { true, true, true, false, '\\' };
static ShortcutKey g_wrapLongCellsShortcut = { true, true, true, false, 'W' };
static ShortcutKey g_autoAlignTableShortcut = { true, true, true, false, 'A' };
static ShortcutKey g_autoFitTableShortcut = { true, true, true, false, 'F' };

static void commandMenuInit()
{
    refreshUiLanguageState();
    applyAutoFormatSettings(pluginConfigFilePath());
    setCommand(alignCommandIndex, commandMenuText(alignCommandIndex), alignTable, &g_alignShortcut, false);
    setCommand(autoAlignTableCommandIndex, commandMenuText(autoAlignTableCommandIndex), toggleAutoAlignTable, &g_autoAlignTableShortcut, g_runtime.autoFormat.autoAlignEnabled());
    setCommand(wrapLongCellsCommandIndex, commandMenuText(wrapLongCellsCommandIndex), wrapLongCells, &g_wrapLongCellsShortcut, false);
    setCommand(autoFitTableCommandIndex, commandMenuText(autoFitTableCommandIndex), toggleAutoFitTable, &g_autoFitTableShortcut, g_runtime.autoFormat.autoFitEnabled());
    setCommand(nextCellCommandIndex, commandMenuText(nextCellCommandIndex), nextCell, &g_nextCellShortcut, false);
    setCommand(previousCellCommandIndex, commandMenuText(previousCellCommandIndex), previousCell, &g_previousCellShortcut, false);
    setCommand(insertRowCommandIndex, commandMenuText(insertRowCommandIndex), insertRowBelow, &g_insertRowShortcut, false);
    setCommand(deleteRowCommandIndex, commandMenuText(deleteRowCommandIndex), deleteRow, &g_deleteRowShortcut, false);
    setCommand(insertColumnCommandIndex, commandMenuText(insertColumnCommandIndex), insertColumnRight, &g_insertColumnShortcut, false);
    setCommand(deleteColumnCommandIndex, commandMenuText(deleteColumnCommandIndex), deleteColumn, &g_deleteColumnShortcut, false);
    setCommand(narrowColumnCommandIndex, commandMenuText(narrowColumnCommandIndex), narrowColumn, &g_narrowColumnShortcut, false);
    setCommand(widenColumnCommandIndex, commandMenuText(widenColumnCommandIndex), widenColumn, &g_widenColumnShortcut, false);
    setCommand(moveRowUpCommandIndex, commandMenuText(moveRowUpCommandIndex), moveRowUp, &g_moveRowUpShortcut, false);
    setCommand(moveRowDownCommandIndex, commandMenuText(moveRowDownCommandIndex), moveRowDown, &g_moveRowDownShortcut, false);
    setCommand(moveColumnLeftCommandIndex, commandMenuText(moveColumnLeftCommandIndex), moveColumnLeft, &g_moveColumnLeftShortcut, false);
    setCommand(moveColumnRightCommandIndex, commandMenuText(moveColumnRightCommandIndex), moveColumnRight, &g_moveColumnRightShortcut, false);
    setCommand(sortRowsAscendingCommandIndex, commandMenuText(sortRowsAscendingCommandIndex), sortRowsAscending, &g_sortRowsAscendingShortcut, false);
    setCommand(sortRowsDescendingCommandIndex, commandMenuText(sortRowsDescendingCommandIndex), sortRowsDescending, &g_sortRowsDescendingShortcut, false);
    setCommand(convertCsvTsvCommandIndex, commandMenuText(convertCsvTsvCommandIndex), convertCsvTsvSelectionToTable, &g_convertCsvTsvShortcut, false);
    setCommand(insertTableCommandIndex, commandMenuText(insertTableCommandIndex), insertTable, &g_insertTableShortcut, false);
    copyMenuName(funcItem[toolbarChooserCommandIndex]._itemName, "Toolbar buttons...");
    funcItem[toolbarChooserCommandIndex]._pFunc = showToolbarButtonChooser;
    funcItem[toolbarChooserCommandIndex]._init2Check = false;
    funcItem[toolbarChooserCommandIndex]._pShKey = nullptr;
    loadToolbarButtonPrefs();
    refreshAutoFitTableUi();
    refreshAutoAlignTableUi();
}

// ASCII '.' is keycode 46, which is also Windows VK_DELETE; the host's
// keycode-to-key-equivalent map translates 46 to the forward-delete key, so
// the Widen column chord would render (and bind) as Ctrl+Alt+Shift+Delete.
// Repair the one affected menu item in place after the host built the menus.
static bool applyWidenColumnKeyEquivalent()
{
    NSString *title = nsText(commandMenuText(widenColumnCommandIndex));
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        if (!top.hasSubmenu) continue;
        NSMenuItem *pluginRoot = [top.submenu itemWithTitle:@"Markdown Table Editor"];
        if (!pluginRoot || !pluginRoot.hasSubmenu) continue;
        NSMenuItem *item = [pluginRoot.submenu itemWithTitle:title];
        if (!item) return false;
        item.keyEquivalent = @".";
        item.keyEquivalentModifierMask = NSEventModifierFlagControl |
            NSEventModifierFlagOption | NSEventModifierFlagShift;
        return true;
    }
    return false;
}

// The plugin submenus are attached to the menu bar after NPPN_READY, so the
// repair retries on the run loop until the item exists.
static void fixupWidenColumnKeyEquivalent(int attempts = 10)
{
    if (applyWidenColumnKeyEquivalent() || attempts <= 0) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        fixupWidenColumnKeyEquivalent(attempts - 1);
    });
}

static void loadPendingAutoFormatSettings()
{
    if (g_runtime.autoFormatSettingsLoaded) return;
    applyAutoFormatSettings(pluginConfigFilePath());
    loadToolbarButtonPrefs();
    refreshAutoFitTableUi();
    refreshAutoAlignTableUi();
}

static void pluginCleanUp()
{
    removeFitToWindowResizeHooksInternal();
    g_runtime.autoFormat = AutoFormatCoordinator();
}

// ── Exports ──────────────────────────────────────────────────────────────

extern "C" NPP_EXPORT void setInfo(NppData data)
{
    nppData = data;
    commandMenuInit();
}

extern "C" NPP_EXPORT const char *getName() { return "Markdown Table Editor"; }

extern "C" NPP_EXPORT FuncItem *getFuncsArray(int *nbF)
{
    if (nbF) *nbF = (int)funcItemCount;
    return funcItem;
}

extern "C" NPP_EXPORT void beNotified(SCNotification *notifyCode)
{
    if (!notifyCode) return;
    switch (notifyCode->nmhdr.code) {
        case NPPN_READY:
        {
            npp(NPPM_ADDSCNMODIFIEDFLAGS, 0,
                SC_MOD_INSERTTEXT | SC_MOD_DELETETEXT | SC_PERFORMED_UNDO | SC_PERFORMED_REDO);
            installFitToWindowResizeHooksInternal();
            refreshUiLanguageState();
            fixupWidenColumnKeyEquivalent();
            loadPendingAutoFormatSettings();
            runInitialAutoTableFormatForCurrentBuffer();
            checkWordWrapAutoFitWarningInternal();
            break;
        }

        case NPPN_FILEOPENED:
        case NPPN_BUFFERACTIVATED:
        {
            refreshAutoFitTableUi();
            refreshAutoAlignTableUi();
            runInitialAutoTableFormatForBuffer(notifyCode);
            checkWordWrapAutoFitWarningInternal();
            break;
        }

        case NPPN_FILECLOSED:
            g_runtime.autoFormat.forgetBuffer(notifyCode->nmhdr.idFrom);
            break;

        case SCN_UPDATEUI:
            handleScintillaUpdateUiInternal(notifyCode);
            break;

        case SCN_MODIFIED:
            handleScintillaModifiedInternal(notifyCode);
            break;

        case NPPN_TBMODIFICATION:
            registerToolbarIcons();
            break;

        case NPPN_SHUTDOWN:
            pluginCleanUp();
            break;

        default:
            break;
    }
}

extern "C" NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) { return 1; }
