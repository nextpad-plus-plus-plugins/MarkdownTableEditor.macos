// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 krotname
//
// macOS port note: declarations for src/PluginLogic.cpp, the
// platform-independent logic extracted verbatim from the upstream
// PluginDefinition.cpp (krotname/NppMarkdownTableEditor 16ab7cf): EOL and
// replacement building, the cell-caret preservation machinery, table-range
// discovery, the auto-format policy predicates and the size limits. The
// Win32-flavoured typedefs and message constants below exist so the
// extracted bodies compile unchanged away from <windows.h>.

#pragma once

#include "MarkdownTableCore.h"

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace MarkdownTablePlugin
{
namespace logic
{
// Win32 / Scintilla spellings used by the verbatim bodies. Each one is
// guarded: when the including translation unit already has the real macro
// (Scintilla.h, the plugin interface header), that macro is used instead and
// expands to the same value inside the extracted code.
typedef intptr_t LRESULT;
typedef unsigned int UINT;
typedef uintptr_t WPARAM;
typedef intptr_t Sci_Position;
#ifndef WM_KEYDOWN
#define WM_KEYDOWN 0x0100
#endif
#ifndef VK_RETURN
#define VK_RETURN 0x0D
#endif
#ifndef SC_MOD_INSERTTEXT
#define SC_MOD_INSERTTEXT 0x01
#endif
#ifndef SC_MOD_DELETETEXT
#define SC_MOD_DELETETEXT 0x02
#endif
#ifndef SC_PERFORMED_UNDO
#define SC_PERFORMED_UNDO 0x20
#endif
#ifndef SC_PERFORMED_REDO
#define SC_PERFORMED_REDO 0x40
#endif
#ifndef SC_MOD_BEFOREINSERT
#define SC_MOD_BEFOREINSERT 0x400
#endif
#ifndef SC_MOD_BEFOREDELETE
#define SC_MOD_BEFOREDELETE 0x800
#endif
#ifndef SC_WRAP_NONE
#define SC_WRAP_NONE 0
#endif
#ifndef NPPN_FILEOPENED
#define NPPN_FILEOPENED 1004
#endif

struct CellBounds
{
	bool found = false;
	std::size_t cellStart = 0;
	std::size_t cellEnd = 0;
	std::size_t contentStart = 0;
	std::size_t contentEnd = 0;
};

struct CellCaretSnapshot
{
	bool valid = false;
	std::size_t row = 0;
	std::size_t logicalRow = 0;
	std::size_t column = 0;
	std::size_t offset = 0;
	std::string prefix;
};

struct CellCaretPosition
{
	bool found = false;
	std::size_t row = 0;
	std::size_t columnOffset = 0;
};

struct LogicalRowMap
{
	std::size_t columns = 0;
	std::vector<std::size_t> baseRowForRow;
	std::vector<std::size_t> logicalRowForRow;
};

struct DocumentTableRange
{
	std::size_t firstLine = 0;
	std::size_t lastLine = 0;
};

struct DocumentTableReplacement
{
	std::size_t firstLine = 0;
	std::size_t lastLine = 0;
	std::string text;
};

// Upstream dialog/limits constants.
const UINT tableSizeMaxColumns = 50;
const UINT tableSizeMaxRows = 200;
const std::size_t wrapStabilizationPassLimit = 8;
const UINT fitToWindowResizeDelayMs = 160;

// Automatic-work bounds (upstream values; automatic work runs on the editor
// thread, so it is bounded before reading text).
extern const LRESULT automaticDocumentByteLimit;
extern const LRESULT automaticDocumentLineLimit;
extern const std::size_t automaticDocumentOutputByteLimit;
extern const Sci_Position automaticTableByteLimit;
extern const std::size_t automaticTableLineLimit;
extern const std::size_t automaticTableColumnLimit;
extern const std::size_t automaticTableCellLimit;
extern const std::size_t automaticTableOutputByteLimit;

// Policy predicates and action mapping.
bool shouldApplyAutoFitAfterAction(MarkdownTable::Action action);
MarkdownTable::Action coreActionForPluginAction(MarkdownTable::Action action);
bool shouldFitToWindowAfterAction(MarkdownTable::Action action);
bool scintillaModificationShouldRunAutoTableFormat(int modificationType);
bool shouldTryQueuedInitialAutoTableFormatForNotification(UINT notificationCode);
bool shouldDeferInitialAutoTableFormatForDocumentLength(LRESULT textLength);
bool standardWordWrapEnabledForMode(LRESULT wrapMode);
bool shouldShowWordWrapAutoFitWarning(bool autoFitEnabled, bool wordWrapEnabled, bool warningSuppressed);
bool shouldPreserveEnterColumn(bool activeEditor, bool emptySelection, bool tableLine, UINT message, WPARAM key);
bool shouldMoveCaretToTarget(Sci_Position currentPosition, std::size_t targetPosition);

// EOL / text assembly.
std::string chooseEol(const std::string &text, const std::string &fallback);
std::string joinLines(const std::vector<std::string> &lines, const std::string &eol);
std::size_t offsetForLineColumn(const std::vector<std::string> &lines, const std::string &eol, std::size_t row, std::size_t columnOffset);
std::string delimitedReplacementText(const std::string &source, const MarkdownTable::EditResult &edit, const std::string &eol);

// Markdown text helpers.
bool markdownSpace(char ch);
bool escapedAt(const std::string &line, std::size_t index);
std::string trimMarkdownSpaces(const std::string &text);
std::size_t nextUtf8ByteOffset(const std::string &text, std::size_t offset);
bool startsWithTablePipe(const std::string &line);
bool isDelimitedLine(const std::string &line);

// Cell-caret preservation.
CellBounds cellBoundsForColumn(const std::string &line, std::size_t column);
std::string fullCellValueForColumn(const std::string &line, std::size_t column);
LogicalRowMap buildLogicalRowMap(const std::vector<std::string> &lines);
CellCaretSnapshot captureCellCaret(const std::string &line, std::size_t row, std::size_t column, std::size_t byteColumn);
CellCaretSnapshot captureLogicalCellCaret(const std::vector<std::string> &lines, std::size_t row, std::size_t column, std::size_t byteColumn);
CellCaretPosition cellCaretPositionInLines(const std::vector<std::string> &lines, const CellCaretSnapshot &snapshot);
void ensureTrailingCellCaretSpaces(std::vector<std::string> &lines, const CellCaretSnapshot &snapshot);
std::size_t columnOffsetForCellCaret(const std::vector<std::string> &lines, const CellCaretSnapshot &snapshot, std::size_t fallback);

// Table discovery and bounded automatic work.
std::vector<DocumentTableRange> findDocumentTableRanges(const std::vector<std::string> &lines);
bool automaticTableWorkAllowed(const std::vector<std::string> &lines);
MarkdownTable::EditResult applyWrappedToWidthUntilStable(const std::vector<std::string> &lines, int row, int column, std::size_t maxTableWidth);
int coreIndex(std::size_t value);
}
}
