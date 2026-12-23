// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 krotname
//
// macOS port note: this file is extracted VERBATIM from the upstream
// PluginDefinition.cpp (krotname/NppMarkdownTableEditor 16ab7cf) - the
// platform-independent text/caret/policy logic that the Windows build keeps
// in one file with the Win32 plumbing. Only the surrounding namespace, the
// includes and the two Win32 typedefs below are port additions; every
// function body is upstream code. See PluginLogic.h for the inventory.

#include "PluginLogic.h"

#include <algorithm>
#include <cstdint>
#include <limits>
#include <string>
#include <vector>

namespace MarkdownTablePlugin
{
namespace logic
{

bool shouldApplyAutoFitAfterAction(MarkdownTable::Action action)
{
	(void)action;
	return false;
}

MarkdownTable::Action coreActionForPluginAction(MarkdownTable::Action action)
{
	return action == MarkdownTable::Action::WrapLongCells
		? MarkdownTable::Action::Align
		: action;
}

bool shouldFitToWindowAfterAction(MarkdownTable::Action action)
{
	return action == MarkdownTable::Action::WrapLongCells;
}

bool scintillaModificationShouldRunAutoTableFormat(int modificationType)
{
	// Only APPLIED text changes may trigger auto-format. Scintilla also
	// emits BeforeDelete|Undo / BeforeDelete|Redo (and the BeforeInsert
	// variants) BEFORE the change is applied; those carry the Undo/Redo
	// bits but editing the buffer inside them corrupts the pending
	// operation. The paired InsertText/DeleteText notification that
	// follows carries the same Undo/Redo bit and is the one to format on.
	if ((modificationType & (SC_MOD_BEFOREINSERT | SC_MOD_BEFOREDELETE)) != 0)
		return false;
	return (modificationType & (SC_MOD_INSERTTEXT | SC_MOD_DELETETEXT)) != 0;
}

bool shouldTryQueuedInitialAutoTableFormatForNotification(UINT notificationCode)
{
	return notificationCode != NPPN_FILEOPENED;
}

bool shouldDeferInitialAutoTableFormatForDocumentLength(LRESULT textLength)
{
	return textLength <= 0;
}

// Automatic work runs on the editor thread. Bound it before reading text;
// explicit table commands remain available regardless of document size.
const LRESULT automaticDocumentByteLimit = 1024 * 1024;
const LRESULT automaticDocumentLineLimit = 10000;
const std::size_t automaticDocumentOutputByteLimit = 1024 * 1024;
const Sci_Position automaticTableByteLimit = 128 * 1024;
const std::size_t automaticTableLineLimit = 500;
const std::size_t automaticTableColumnLimit = 64;
const std::size_t automaticTableCellLimit = 8192;
const std::size_t automaticTableOutputByteLimit = 256 * 1024;

MarkdownTable::EditResult applyWrappedToWidthUntilStable(const std::vector<std::string> &lines, int row, int column, std::size_t maxTableWidth)
{
	MarkdownTable::EditResult current = MarkdownTable::applyWrappedToWidth(lines, row, column, maxTableWidth);
	if (!current.ok)
		return current;

	for (std::size_t pass = 1; pass < wrapStabilizationPassLimit; ++pass)
	{
		MarkdownTable::EditResult next = MarkdownTable::applyWrappedToWidth(
			current.lines,
			coreIndex(current.targetRow),
			coreIndex(current.targetColumn),
			maxTableWidth);
		if (!next.ok)
			break;

		const bool stable = next.lines == current.lines;
		current = next;
		if (stable)
			break;
	}

	return current;
}

int coreIndex(std::size_t value)
{
	const std::size_t maxInt = static_cast<std::size_t>((std::numeric_limits<int>::max)());
	return value > maxInt ? (std::numeric_limits<int>::max)() : static_cast<int>(value);
}

bool standardWordWrapEnabledForMode(LRESULT wrapMode)
{
	return wrapMode != SC_WRAP_NONE;
}

bool shouldShowWordWrapAutoFitWarning(bool autoFitEnabled, bool wordWrapEnabled, bool warningSuppressed)
{
	return autoFitEnabled && wordWrapEnabled && !warningSuppressed;
}

bool shouldPreserveEnterColumn(bool activeEditor, bool emptySelection, bool tableLine, UINT message, WPARAM key)
{
	return activeEditor && emptySelection && tableLine && message == WM_KEYDOWN && key == VK_RETURN;
}

std::string chooseEol(const std::string &text, const std::string &fallback)
{
	if (text.find("\r\n") != std::string::npos)
		return "\r\n";
	if (text.find('\r') != std::string::npos)
		return "\r";
	if (text.find('\n') != std::string::npos)
		return "\n";
	return fallback;
}

std::string joinLines(const std::vector<std::string> &lines, const std::string &eol)
{
	std::string result;
	for (std::size_t i = 0; i < lines.size(); ++i)
	{
		if (i != 0)
			result += eol;
		result += lines[i];
	}
	return result;
}

std::vector<DocumentTableRange> findDocumentTableRanges(const std::vector<std::string> &lines)
{
	std::vector<DocumentTableRange> ranges;
	const std::vector<MarkdownTable::TableRange> coreRanges = MarkdownTable::findTableRanges(lines);
	for (std::size_t i = 0; i < coreRanges.size(); ++i)
	{
		DocumentTableRange range;
		range.firstLine = coreRanges[i].firstRow;
		range.lastLine = coreRanges[i].lastRow;
		ranges.push_back(range);
	}
	return ranges;
}

bool automaticTableWorkAllowed(const std::vector<std::string> &lines)
{
	if (lines.empty())
		return false;
	std::size_t estimatedColumns = 1;
	std::size_t maximumLineBytes = 0;
	for (std::size_t i = 0; i < lines.size(); ++i)
	{
		// Counting every pipe intentionally overestimates escaped/outer delimiters.
		estimatedColumns = (std::max)(estimatedColumns, 1 + static_cast<std::size_t>(std::count(lines[i].begin(), lines[i].end(), '|')));
		maximumLineBytes = (std::max)(maximumLineBytes, lines[i].size());
	}
	if (estimatedColumns > automaticTableColumnLimit || lines.size() > automaticTableCellLimit / estimatedColumns)
		return false;
	// Each cell is no wider than its source line; allow delimiters, padding and EOL.
	return maximumLineBytes + 4 <= automaticTableOutputByteLimit / (estimatedColumns * lines.size());
}

std::size_t offsetForLineColumn(const std::vector<std::string> &lines, const std::string &eol, std::size_t row, std::size_t columnOffset)
{
	std::size_t offset = 0;
	for (std::size_t i = 0; i < row && i < lines.size(); ++i)
		offset += lines[i].size() + eol.size();
	return offset + columnOffset;
}

bool markdownSpace(char ch)
{
	return ch == ' ' || ch == '\t';
}

bool escapedAt(const std::string &line, std::size_t index)
{
	std::size_t backslashes = 0;
	while (index > 0 && line[index - 1] == '\\')
	{
		++backslashes;
		--index;
	}
	return (backslashes % 2) == 1;
}

std::string trimMarkdownSpaces(const std::string &text)
{
	std::size_t first = 0;
	while (first < text.size() && markdownSpace(text[first]))
		++first;

	std::size_t last = text.size();
	while (last > first && markdownSpace(text[last - 1]))
		--last;

	return text.substr(first, last - first);
}

std::string trimLeadingMarkdownSpaces(const std::string &text)
{
	std::size_t first = 0;
	while (first < text.size() && markdownSpace(text[first]))
		++first;
	return text.substr(first);
}

std::string withoutMarkdownSpaces(const std::string &text)
{
	std::string compact;
	compact.reserve(text.size());
	for (std::size_t i = 0; i < text.size(); ++i)
	{
		if (!markdownSpace(text[i]))
			compact.push_back(text[i]);
	}
	return compact;
}

std::size_t trailingMarkdownSpaceCount(const std::string &text)
{
	std::size_t count = 0;
	for (std::size_t i = text.size(); i > 0 && markdownSpace(text[i - 1]); --i)
		++count;
	return count;
}

std::string withoutTrailingMarkdownSpaces(const std::string &text)
{
	const std::size_t trailing = trailingMarkdownSpaceCount(text);
	return trailing == 0 ? text : text.substr(0, text.size() - trailing);
}

std::size_t nextUtf8ByteOffset(const std::string &text, std::size_t offset)
{
	if (offset >= text.size())
		return text.size();

	const unsigned char ch = static_cast<unsigned char>(text[offset]);
	std::size_t width = 1;
	if ((ch & 0x80) == 0)
		width = 1;
	else if ((ch & 0xE0) == 0xC0)
		width = 2;
	else if ((ch & 0xF0) == 0xE0)
		width = 3;
	else if ((ch & 0xF8) == 0xF0)
		width = 4;

	if (offset + width > text.size())
		return text.size();
	return offset + width;
}

std::size_t originalOffsetForCompactPrefix(const std::string &text, std::size_t compactBytes)
{
	std::size_t offset = 0;
	std::size_t seen = 0;
	while (offset < text.size() && seen < compactBytes)
	{
		if (markdownSpace(text[offset]))
		{
			++offset;
			continue;
		}

		const std::size_t next = nextUtf8ByteOffset(text, offset);
		seen += next - offset;
		offset = next;
	}
	return offset;
}

std::size_t simpleDisplayWidth(const std::string &text)
{
	std::size_t width = 0;
	for (std::size_t offset = 0; offset < text.size(); offset = nextUtf8ByteOffset(text, offset))
		++width;
	return width;
}

bool isPluginSeparatorCell(const std::string &cell)
{
	const std::string value = trimMarkdownSpaces(cell);
	bool hasDash = false;
	for (std::size_t i = 0; i < value.size(); ++i)
	{
		if (value[i] == '-')
			hasDash = true;
		else if (value[i] != ':')
			return false;
	}
	return hasDash;
}

bool isPluginSeparatorRow(const std::vector<std::string> &cells)
{
	if (cells.empty())
		return false;
	for (std::size_t i = 0; i < cells.size(); ++i)
	{
		if (!isPluginSeparatorCell(cells[i]))
			return false;
	}
	return true;
}

bool pluginCellHasText(const std::string &cell)
{
	return !trimMarkdownSpaces(cell).empty();
}

std::size_t pluginNonEmptyCellCount(const std::vector<std::string> &cells)
{
	std::size_t count = 0;
	for (std::size_t i = 0; i < cells.size(); ++i)
	{
		if (pluginCellHasText(cells[i]))
			++count;
	}
	return count;
}

bool isPluginAsciiAlphaNumeric(unsigned char ch)
{
	return (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9');
}

bool isPluginWordContinuationStart(const std::string &value)
{
	if (value.empty())
		return false;
	const unsigned char ch = static_cast<unsigned char>(value[0]);
	return isPluginAsciiAlphaNumeric(ch) || ch == '_' || ch >= 0x80;
}

bool isPluginWordContinuationEnd(const std::string &value)
{
	const std::string trimmed = trimMarkdownSpaces(value);
	if (trimmed.empty())
		return false;
	const unsigned char ch = static_cast<unsigned char>(trimmed[trimmed.size() - 1]);
	return isPluginAsciiAlphaNumeric(ch) || ch == '_' || ch == '-' || ch >= 0x80;
}

std::string pluginFirstToken(const std::string &value)
{
	std::size_t end = 0;
	while (end < value.size() && !markdownSpace(value[end]))
		end = nextUtf8ByteOffset(value, end);
	return value.substr(0, end);
}

bool pluginLooksLikeSplitWordRemainder(const std::string &token)
{
	if (token.empty())
		return false;

	const std::size_t width = simpleDisplayWidth(token);
	const unsigned char first = static_cast<unsigned char>(token[0]);
	if (first >= 0x80)
		return width <= 4;
	return width <= 2;
}

bool shouldJoinPluginContinuationWithoutSpace(const std::string &target, const std::string &continuation)
{
	const std::string targetValue = trimMarkdownSpaces(target);
	const std::string continuationValue = trimMarkdownSpaces(continuation);
	if (targetValue.empty() || continuationValue.empty())
		return false;
	if (!isPluginWordContinuationEnd(targetValue) || !isPluginWordContinuationStart(continuationValue))
		return false;

	const unsigned char targetEnd = static_cast<unsigned char>(targetValue[targetValue.size() - 1]);
	const unsigned char continuationStart = static_cast<unsigned char>(continuationValue[0]);
	if (targetEnd == '-' && (isPluginAsciiAlphaNumeric(continuationStart) || continuationStart >= 0x80))
		return true;

	return pluginLooksLikeSplitWordRemainder(pluginFirstToken(continuationValue));
}

void appendPluginContinuationCell(std::string &target, const std::string &continuation, bool preserveTrailingSpaces)
{
	const std::string value = preserveTrailingSpaces
		? trimLeadingMarkdownSpaces(continuation)
		: trimMarkdownSpaces(continuation);
	if (value.empty())
		return;
	if (!trimMarkdownSpaces(target).empty() && !shouldJoinPluginContinuationWithoutSpace(target, value))
		target += " ";
	target += value;
}

CellBounds cellBoundsForColumn(const std::string &line, std::size_t column)
{
	CellBounds bounds;
	std::size_t first = 0;
	while (first < line.size() && markdownSpace(line[first]))
		++first;

	std::size_t last = line.size();
	while (last > first && markdownSpace(line[last - 1]))
		--last;

	if (first < last && line[first] == '|' && !escapedAt(line, first))
		++first;
	if (last > first && line[last - 1] == '|' && !escapedAt(line, last - 1))
		--last;

	std::size_t cellStart = first;
	std::size_t currentColumn = 0;
	for (std::size_t i = first; i <= last; ++i)
	{
		const bool atCellEnd = i == last || (line[i] == '|' && !escapedAt(line, i));
		if (!atCellEnd)
			continue;

		if (currentColumn == column)
		{
			std::size_t contentStart = cellStart;
			while (contentStart < i && markdownSpace(line[contentStart]))
				++contentStart;

			std::size_t contentEnd = i;
			while (contentEnd > contentStart && markdownSpace(line[contentEnd - 1]))
				--contentEnd;

			bounds.found = true;
			bounds.cellStart = cellStart;
			bounds.cellEnd = i;
			bounds.contentStart = contentStart;
			bounds.contentEnd = contentEnd;
			return bounds;
		}

		++currentColumn;
		cellStart = i + 1;
	}

	return bounds;
}

std::string fullCellValueForColumn(const std::string &line, std::size_t column)
{
	const CellBounds bounds = cellBoundsForColumn(line, column);
	if (!bounds.found)
		return std::string();
	return line.substr(bounds.contentStart, bounds.contentEnd - bounds.contentStart);
}

std::string cellPrefixForColumn(const std::string &line, std::size_t column, std::size_t byteColumn)
{
	const CellBounds bounds = cellBoundsForColumn(line, column);
	if (!bounds.found)
		return std::string();

	const std::size_t clampedColumn = (std::min)(byteColumn, line.size());
	if (clampedColumn <= bounds.contentStart)
		return std::string();

	return line.substr(bounds.contentStart, (std::min)(clampedColumn, bounds.cellEnd) - bounds.contentStart);
}

std::size_t tableColumnCount(const std::vector<std::string> &lines)
{
	std::size_t columns = 0;
	for (std::size_t row = 0; row < lines.size(); ++row)
	{
		for (std::size_t column = 0;; ++column)
		{
			if (!cellBoundsForColumn(lines[row], column).found)
				break;
			columns = (std::max)(columns, column + 1);
		}
	}
	return columns;
}

std::vector<std::string> rowCellsForColumns(const std::string &line, std::size_t columns)
{
	std::vector<std::string> cells;
	cells.reserve(columns);
	for (std::size_t column = 0; column < columns; ++column)
		cells.push_back(fullCellValueForColumn(line, column));
	return cells;
}

bool isLikelyPluginContinuationRow(const std::vector<std::string> &row, const std::vector<std::string> &baseRow, std::size_t columns)
{
	if (columns < 2 || row.size() < columns || baseRow.size() < columns)
		return false;

	const std::size_t nonEmpty = pluginNonEmptyCellCount(row);
	if (nonEmpty == 0 || nonEmpty == columns)
		return false;

	std::size_t emptyWhereBaseHasText = 0;
	for (std::size_t column = 0; column < columns; ++column)
	{
		if (!pluginCellHasText(row[column]) && pluginCellHasText(baseRow[column]))
			++emptyWhereBaseHasText;
	}

	const std::size_t requiredAnchors = (std::max)(static_cast<std::size_t>(1), columns / 3);
	return emptyWhereBaseHasText >= requiredAnchors;
}

void appendPluginContinuationCells(std::vector<std::string> &target, const std::vector<std::string> &continuation, std::size_t columns)
{
	if (target.size() < columns)
		target.resize(columns);

	for (std::size_t column = 0; column < columns && column < continuation.size(); ++column)
		appendPluginContinuationCell(target[column], continuation[column], false);
}

LogicalRowMap buildLogicalRowMap(const std::vector<std::string> &lines)
{
	LogicalRowMap map;
	map.columns = tableColumnCount(lines);
	map.baseRowForRow.assign(lines.size(), static_cast<std::size_t>(-1));
	map.logicalRowForRow.assign(lines.size(), static_cast<std::size_t>(-1));
	if (map.columns == 0)
		return map;

	std::size_t separatorRow = static_cast<std::size_t>(-1);
	std::vector<std::vector<std::string>> cellsByRow;
	cellsByRow.reserve(lines.size());
	for (std::size_t row = 0; row < lines.size(); ++row)
	{
		cellsByRow.push_back(rowCellsForColumns(lines[row], map.columns));
		if (separatorRow == static_cast<std::size_t>(-1) && isPluginSeparatorRow(cellsByRow.back()))
			separatorRow = row;
	}

	std::size_t baseRow = static_cast<std::size_t>(-1);
	std::size_t baseLogicalRow = static_cast<std::size_t>(-1);
	std::size_t nextLogicalRow = 0;
	std::vector<std::string> baseCells;
	for (std::size_t row = 0; row < lines.size(); ++row)
	{
		const bool separator = row == separatorRow;
		const bool canBeContinuation = separatorRow != static_cast<std::size_t>(-1)
			&& row > separatorRow
			&& baseRow != static_cast<std::size_t>(-1)
			&& !separator;
		const bool continuation = canBeContinuation && isLikelyPluginContinuationRow(cellsByRow[row], baseCells, map.columns);
		if (continuation)
		{
			map.baseRowForRow[row] = baseRow;
			map.logicalRowForRow[row] = baseLogicalRow;
			appendPluginContinuationCells(baseCells, cellsByRow[row], map.columns);
			continue;
		}

		baseRow = row;
		baseLogicalRow = nextLogicalRow++;
		baseCells = cellsByRow[row];
		map.baseRowForRow[row] = baseRow;
		map.logicalRowForRow[row] = baseLogicalRow;
	}

	return map;
}

CellCaretSnapshot captureCellCaret(const std::string &line, std::size_t row, std::size_t column, std::size_t byteColumn)
{
	CellCaretSnapshot snapshot;
	const CellBounds bounds = cellBoundsForColumn(line, column);
	if (!bounds.found)
		return snapshot;

	const std::size_t clampedColumn = (std::min)(byteColumn, line.size());
	std::size_t offset = 0;
	if (clampedColumn > bounds.contentStart)
		offset = (std::min)(clampedColumn, bounds.cellEnd) - bounds.contentStart;

	snapshot.valid = true;
	snapshot.row = row;
	snapshot.column = column;
	snapshot.offset = offset;
	snapshot.prefix = line.substr(bounds.contentStart, offset);
	return snapshot;
}

CellCaretSnapshot captureLogicalCellCaret(const std::vector<std::string> &lines, std::size_t row, std::size_t column, std::size_t byteColumn)
{
	if (row >= lines.size())
		return CellCaretSnapshot();

	CellCaretSnapshot snapshot = captureCellCaret(lines[row], row, column, byteColumn);
	if (!snapshot.valid)
		return snapshot;

	const LogicalRowMap map = buildLogicalRowMap(lines);
	if (row >= map.baseRowForRow.size() || map.baseRowForRow[row] == static_cast<std::size_t>(-1))
		return snapshot;

	const std::size_t baseRow = map.baseRowForRow[row];
	snapshot.logicalRow = map.logicalRowForRow[row];
	snapshot.prefix.clear();
	for (std::size_t physicalRow = baseRow; physicalRow <= row && physicalRow < lines.size(); ++physicalRow)
	{
		if (map.baseRowForRow[physicalRow] != baseRow)
			continue;
		const bool current = physicalRow == row;
		const std::string fragment = current
			? cellPrefixForColumn(lines[physicalRow], column, byteColumn)
			: fullCellValueForColumn(lines[physicalRow], column);
		appendPluginContinuationCell(snapshot.prefix, fragment, current);
	}
	snapshot.offset = snapshot.prefix.size();
	return snapshot;
}

CellCaretPosition cellCaretPositionInLines(const std::vector<std::string> &lines, const CellCaretSnapshot &snapshot)
{
	CellCaretPosition position;
	if (!snapshot.valid || lines.empty())
		return position;

	const std::size_t trailingSpaces = trailingMarkdownSpaceCount(snapshot.prefix);
	if (trailingSpaces > 0)
	{
		CellCaretSnapshot visibleSnapshot = snapshot;
		visibleSnapshot.prefix = withoutTrailingMarkdownSpaces(snapshot.prefix);
		visibleSnapshot.offset = visibleSnapshot.prefix.size();
		position = cellCaretPositionInLines(lines, visibleSnapshot);
		if (position.found && position.row < lines.size())
		{
			const CellBounds bounds = cellBoundsForColumn(lines[position.row], snapshot.column);
			if (bounds.found)
				position.columnOffset = (std::min)(position.columnOffset + trailingSpaces, bounds.cellEnd);
		}
		return position;
	}

	const LogicalRowMap map = buildLogicalRowMap(lines);
	if (map.logicalRowForRow.empty())
		return position;

	std::size_t baseRow = static_cast<std::size_t>(-1);
	for (std::size_t row = 0; row < map.logicalRowForRow.size(); ++row)
	{
		if (map.logicalRowForRow[row] == snapshot.logicalRow && map.baseRowForRow[row] == row)
		{
			baseRow = row;
			break;
		}
	}

	if (baseRow == static_cast<std::size_t>(-1))
	{
		if (snapshot.row >= lines.size())
			return position;
		baseRow = snapshot.row;
	}

	std::string logicalPrefix;
	for (std::size_t row = baseRow; row < lines.size(); ++row)
	{
		if (row >= map.baseRowForRow.size() || map.baseRowForRow[row] != baseRow)
			break;

		const std::string value = fullCellValueForColumn(lines[row], snapshot.column);
		if (value.empty())
			continue;

		const bool joinWithoutSpace = trimMarkdownSpaces(logicalPrefix).empty()
			|| shouldJoinPluginContinuationWithoutSpace(logicalPrefix, value);
		const std::string separator = joinWithoutSpace ? std::string() : std::string(" ");
		const std::string candidate = logicalPrefix + separator + value;
		const std::string compactSnapshotPrefix = withoutMarkdownSpaces(snapshot.prefix);
		const std::string compactCandidate = withoutMarkdownSpaces(candidate);
		const bool compactMatch = !compactSnapshotPrefix.empty()
			&& compactSnapshotPrefix.size() <= compactCandidate.size()
			&& compactCandidate.compare(0, compactSnapshotPrefix.size(), compactSnapshotPrefix) == 0;
		if (snapshot.prefix.size() <= candidate.size()
			&& candidate.compare(0, snapshot.prefix.size(), snapshot.prefix) == 0)
		{
			const std::size_t offsetInAddedText = snapshot.prefix.size() - logicalPrefix.size();
			const std::size_t offsetInValue = offsetInAddedText > separator.size()
				? offsetInAddedText - separator.size()
				: 0;
			const CellBounds bounds = cellBoundsForColumn(lines[row], snapshot.column);
			if (!bounds.found)
				break;

			position.found = true;
			position.row = row;
			position.columnOffset = (std::min)(bounds.contentStart + offsetInValue, bounds.contentEnd);
			return position;
		}
		if (compactMatch)
		{
			const std::size_t offsetInCandidate = originalOffsetForCompactPrefix(candidate, compactSnapshotPrefix.size());
			if (offsetInCandidate >= logicalPrefix.size())
			{
				const std::size_t offsetInAddedText = offsetInCandidate - logicalPrefix.size();
				const std::size_t offsetInValue = offsetInAddedText > separator.size()
					? offsetInAddedText - separator.size()
					: 0;
				const CellBounds bounds = cellBoundsForColumn(lines[row], snapshot.column);
				if (!bounds.found)
					break;

				position.found = true;
				position.row = row;
				position.columnOffset = (std::min)(bounds.contentStart + offsetInValue, bounds.contentEnd);
				return position;
			}
		}

		if (snapshot.prefix.size() >= candidate.size()
			&& snapshot.prefix.compare(0, candidate.size(), candidate) == 0)
		{
			logicalPrefix = candidate;
			continue;
		}
		if (compactSnapshotPrefix.size() >= compactCandidate.size()
			&& compactSnapshotPrefix.compare(0, compactCandidate.size(), compactCandidate) == 0)
		{
			logicalPrefix = candidate;
			continue;
		}

		break;
	}

	const std::size_t fallbackRow = (std::min)(baseRow, lines.size() - 1);
	const CellBounds bounds = cellBoundsForColumn(lines[fallbackRow], snapshot.column);
	if (!bounds.found)
		return position;

	position.found = true;
	position.row = fallbackRow;
	position.columnOffset = (std::min)(bounds.contentStart + snapshot.offset, bounds.contentEnd);
	return position;
}

void ensureTrailingCellCaretSpaces(std::vector<std::string> &lines, const CellCaretSnapshot &snapshot)
{
	const std::size_t trailingSpaces = trailingMarkdownSpaceCount(snapshot.prefix);
	if (trailingSpaces == 0)
		return;

	CellCaretSnapshot visibleSnapshot = snapshot;
	visibleSnapshot.prefix = withoutTrailingMarkdownSpaces(snapshot.prefix);
	visibleSnapshot.offset = visibleSnapshot.prefix.size();
	const CellCaretPosition position = cellCaretPositionInLines(lines, visibleSnapshot);
	if (!position.found || position.row >= lines.size())
		return;

	const CellBounds bounds = cellBoundsForColumn(lines[position.row], snapshot.column);
	if (!bounds.found)
		return;

	const std::size_t insertAt = (std::min)((std::max)(position.columnOffset, bounds.contentStart), bounds.cellEnd);
	lines[position.row].insert(insertAt, trailingSpaces, ' ');
}

std::size_t columnOffsetForCellCaret(const std::vector<std::string> &lines, const CellCaretSnapshot &snapshot, std::size_t fallback)
{
	const CellCaretPosition position = cellCaretPositionInLines(lines, snapshot);
	return position.found ? position.columnOffset : fallback;
}

bool shouldMoveCaretToTarget(Sci_Position currentPosition, std::size_t targetPosition)
{
	const std::size_t current = currentPosition > 0 ? static_cast<std::size_t>(currentPosition) : 0;
	return current != targetPosition;
}

std::string delimitedReplacementText(const std::string &source, const MarkdownTable::EditResult &edit, const std::string &eol)
{
	std::string replacement = joinLines(edit.lines, eol);
	std::size_t end = source.size();
	while (end > 0 && (source[end - 1] == '\r' || source[end - 1] == '\n'))
	{
		const char last = source[--end];
		if (last == '\n' && end > 0 && source[end - 1] == '\r')
			--end;
		replacement += eol;
	}
	return replacement;
}

bool startsWithTablePipe(const std::string &line)
{
	const std::size_t first = line.find_first_not_of(" \t\r\n\f\v");
	return first != std::string::npos && line[first] == '|';
}

bool isDelimitedLine(const std::string &line)
{
	bool inQuotes = false;
	for (std::size_t i = 0; i < line.size(); ++i)
	{
		const char ch = line[i];
		if (inQuotes)
		{
			if (ch == '"' && i + 1 < line.size() && line[i + 1] == '"')
				++i;
			else if (ch == '"')
				inQuotes = false;
		}
		else if (ch == '"')
		{
			inQuotes = true;
		}
		else if (ch == ',' || ch == '\t')
		{
			return true;
		}
	}
	return false;
}


}
}
