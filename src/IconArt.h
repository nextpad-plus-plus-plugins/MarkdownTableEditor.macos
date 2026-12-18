// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 krotname
//
// macOS port note: the toolbar icon pixel art, extracted VERBATIM from the
// upstream PluginDefinition.cpp (krotname/NppMarkdownTableEditor 16ab7cf).
// Every icon is drawn in code into a 16x16 ARGB buffer; the Windows build
// turns the buffer into HICONs at runtime, this port runs the same code in
// tools/make_toolbar_icons.mm to emit the PNG files the host loads. Only
// the namespace, the includes and the `inline` keywords are port additions.

#pragma once

#include "PluginCommands.h"

#include <cstddef>
#include <cstdint>

namespace MarkdownTablePlugin
{
namespace icons
{

inline std::uint32_t argb(unsigned char alpha, unsigned char red, unsigned char green, unsigned char blue)
{
	return (static_cast<std::uint32_t>(alpha) << 24) |
		(static_cast<std::uint32_t>(red) << 16) |
		(static_cast<std::uint32_t>(green) << 8) |
		static_cast<std::uint32_t>(blue);
}

inline void setIconPixel(std::uint32_t *pixels, int x, int y, std::uint32_t color)
{
	if (!pixels || x < 0 || x >= 16 || y < 0 || y >= 16)
		return;
	pixels[y * 16 + x] = color;
}

inline void drawIconHorizontalLine(std::uint32_t *pixels, int x1, int x2, int y, std::uint32_t color)
{
	for (int x = x1; x <= x2; ++x)
		setIconPixel(pixels, x, y, color);
}

inline void drawIconVerticalLine(std::uint32_t *pixels, int x, int y1, int y2, std::uint32_t color)
{
	for (int y = y1; y <= y2; ++y)
		setIconPixel(pixels, x, y, color);
}

enum class ToolbarIconKind
{
	TableFitWidth,
	TableAutoFitWidth,
	TableAlign,
	TableAutoAlign,
	TableNextCell,
	TablePreviousCell,
	TableInsertRow,
	TableDeleteRow,
	TableInsertColumn,
	TableDeleteColumn,
	TableNarrowColumn,
	TableWidenColumn,
	TableMoveRowUp,
	TableMoveRowDown,
	TableMoveColumnLeft,
	TableMoveColumnRight,
	TableSortAscending,
	TableSortDescending,
	TableConvertDelimited,
	TableInsertTable
};

inline void clearIcon(std::uint32_t *pixels)
{
	for (int y = 0; y < 16; ++y)
		for (int x = 0; x < 16; ++x)
			pixels[y * 16 + x] = argb(0, 0, 0, 0);
}

inline void drawMdBadge(std::uint32_t *pixels, std::uint32_t color)
{
	drawIconVerticalLine(pixels, 1, 1, 5, color);
	drawIconVerticalLine(pixels, 5, 1, 5, color);
	setIconPixel(pixels, 2, 2, color);
	setIconPixel(pixels, 3, 3, color);
	setIconPixel(pixels, 4, 2, color);

	drawIconVerticalLine(pixels, 7, 1, 5, color);
	drawIconHorizontalLine(pixels, 7, 10, 1, color);
	drawIconHorizontalLine(pixels, 7, 10, 5, color);
	drawIconVerticalLine(pixels, 11, 2, 4, color);
}

inline void drawMiniTable(std::uint32_t *pixels, std::uint32_t grid, std::uint32_t muted)
{
	drawIconHorizontalLine(pixels, 1, 14, 8, grid);
	drawIconHorizontalLine(pixels, 1, 14, 11, muted);
	drawIconHorizontalLine(pixels, 1, 14, 14, grid);
	drawIconVerticalLine(pixels, 1, 8, 14, grid);
	drawIconVerticalLine(pixels, 7, 8, 14, muted);
	drawIconVerticalLine(pixels, 14, 8, 14, grid);
}

inline void drawAlignRows(std::uint32_t *pixels, std::uint32_t accent)
{
	drawIconHorizontalLine(pixels, 3, 12, 9, accent);
	drawIconHorizontalLine(pixels, 3, 12, 10, accent);
	drawIconHorizontalLine(pixels, 3, 12, 12, accent);
	drawIconHorizontalLine(pixels, 3, 12, 13, accent);
}

inline void drawFitWidthArrows(std::uint32_t *pixels, std::uint32_t accent)
{
	drawIconHorizontalLine(pixels, 4, 11, 4, accent);
	drawIconHorizontalLine(pixels, 4, 11, 5, accent);
	drawIconVerticalLine(pixels, 2, 3, 5, accent);
	drawIconVerticalLine(pixels, 13, 3, 5, accent);
	setIconPixel(pixels, 3, 4, accent);
	setIconPixel(pixels, 4, 3, accent);
	setIconPixel(pixels, 4, 5, accent);
	setIconPixel(pixels, 12, 4, accent);
	setIconPixel(pixels, 11, 3, accent);
	setIconPixel(pixels, 11, 5, accent);
}

inline void drawAutoCorner(std::uint32_t *pixels, std::uint32_t accent)
{
	drawIconHorizontalLine(pixels, 10, 13, 1, accent);
	drawIconVerticalLine(pixels, 13, 1, 4, accent);
	setIconPixel(pixels, 12, 5, accent);
	setIconPixel(pixels, 11, 4, accent);
	setIconPixel(pixels, 10, 4, accent);
	setIconPixel(pixels, 10, 5, accent);
}

inline void drawColumnResizeArrows(std::uint32_t *pixels, std::uint32_t accent, bool widen)
{
	drawIconHorizontalLine(pixels, 2, 6, 4, accent);
	drawIconHorizontalLine(pixels, 9, 13, 4, accent);
	if (widen)
	{
		setIconPixel(pixels, 3, 3, accent);
		setIconPixel(pixels, 3, 5, accent);
		setIconPixel(pixels, 12, 3, accent);
		setIconPixel(pixels, 12, 5, accent);
	}
	else
	{
		setIconPixel(pixels, 5, 3, accent);
		setIconPixel(pixels, 5, 5, accent);
		setIconPixel(pixels, 10, 3, accent);
		setIconPixel(pixels, 10, 5, accent);
	}
}

inline void drawIconPlus(std::uint32_t *pixels, int x, int y, std::uint32_t color)
{
	drawIconHorizontalLine(pixels, x - 2, x + 2, y, color);
	drawIconVerticalLine(pixels, x, y - 2, y + 2, color);
}

inline void drawIconMinus(std::uint32_t *pixels, int x, int y, std::uint32_t color)
{
	drawIconHorizontalLine(pixels, x - 2, x + 2, y, color);
}

inline void drawArrowRight(std::uint32_t *pixels, int x1, int x2, int y, std::uint32_t color)
{
	drawIconHorizontalLine(pixels, x1, x2, y, color);
	setIconPixel(pixels, x2 - 1, y - 1, color);
	setIconPixel(pixels, x2 - 2, y - 2, color);
	setIconPixel(pixels, x2 - 1, y + 1, color);
	setIconPixel(pixels, x2 - 2, y + 2, color);
}

inline void drawArrowLeft(std::uint32_t *pixels, int x1, int x2, int y, std::uint32_t color)
{
	drawIconHorizontalLine(pixels, x1, x2, y, color);
	setIconPixel(pixels, x1 + 1, y - 1, color);
	setIconPixel(pixels, x1 + 2, y - 2, color);
	setIconPixel(pixels, x1 + 1, y + 1, color);
	setIconPixel(pixels, x1 + 2, y + 2, color);
}

inline void drawArrowDown(std::uint32_t *pixels, int x, int y1, int y2, std::uint32_t color)
{
	drawIconVerticalLine(pixels, x, y1, y2, color);
	setIconPixel(pixels, x - 1, y2 - 1, color);
	setIconPixel(pixels, x - 2, y2 - 2, color);
	setIconPixel(pixels, x + 1, y2 - 1, color);
	setIconPixel(pixels, x + 2, y2 - 2, color);
}

inline void drawArrowUp(std::uint32_t *pixels, int x, int y1, int y2, std::uint32_t color)
{
	drawIconVerticalLine(pixels, x, y1, y2, color);
	setIconPixel(pixels, x - 1, y1 + 1, color);
	setIconPixel(pixels, x - 2, y1 + 2, color);
	setIconPixel(pixels, x + 1, y1 + 1, color);
	setIconPixel(pixels, x + 2, y1 + 2, color);
}

inline void drawHighlightedRow(std::uint32_t *pixels, std::uint32_t color)
{
	drawIconHorizontalLine(pixels, 2, 13, 11, color);
	drawIconHorizontalLine(pixels, 2, 13, 12, color);
}

inline void drawHighlightedColumn(std::uint32_t *pixels, std::uint32_t color)
{
	drawIconVerticalLine(pixels, 7, 9, 13, color);
	drawIconVerticalLine(pixels, 8, 9, 13, color);
}

inline void drawSortBars(std::uint32_t *pixels, std::uint32_t color, bool descending)
{
	const int widths[3] = { 4, 6, 8 };
	for (int row = 0; row < 3; ++row)
	{
		const int width = descending ? widths[2 - row] : widths[row];
		const int y = 3 + row * 3;
		drawIconHorizontalLine(pixels, 2, 2 + width, y, color);
		drawIconHorizontalLine(pixels, 2, 2 + width, y + 1, color);
	}
	if (descending)
		drawArrowDown(pixels, 13, 2, 11, color);
	else
		drawArrowUp(pixels, 13, 2, 11, color);
}

inline void drawDelimitedDots(std::uint32_t *pixels, std::uint32_t color)
{
	for (int y = 2; y <= 5; y += 3)
	{
		setIconPixel(pixels, 2, y, color);
		setIconPixel(pixels, 5, y, color);
		setIconPixel(pixels, 8, y, color);
	}
	drawArrowRight(pixels, 9, 13, 4, color);
}

inline void drawMarkdownToolbarIcon(std::uint32_t *pixels, bool darkMode, ToolbarIconKind kind)
{
	const std::uint32_t grid = darkMode ? argb(255, 248, 250, 252) : argb(255, 12, 18, 28);
	const std::uint32_t muted = darkMode ? argb(255, 190, 202, 216) : argb(255, 74, 85, 104);
	const std::uint32_t fitAccent = darkMode ? argb(255, 255, 82, 82) : argb(255, 232, 0, 32);
	const std::uint32_t alignAccent = darkMode ? argb(255, 64, 176, 255) : argb(255, 0, 88, 255);
	const std::uint32_t editAccent = darkMode ? argb(255, 74, 222, 128) : argb(255, 22, 163, 74);

	clearIcon(pixels);
	if (kind == ToolbarIconKind::TableFitWidth || kind == ToolbarIconKind::TableAutoFitWidth)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		drawFitWidthArrows(pixels, fitAccent);
		if (kind == ToolbarIconKind::TableAutoFitWidth)
			drawAutoCorner(pixels, alignAccent);
	}
	else if (kind == ToolbarIconKind::TableAlign || kind == ToolbarIconKind::TableAutoAlign)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		drawAlignRows(pixels, alignAccent);
		if (kind == ToolbarIconKind::TableAutoAlign)
			drawAutoCorner(pixels, fitAccent);
	}
	else if (kind == ToolbarIconKind::TableNextCell || kind == ToolbarIconKind::TablePreviousCell)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		if (kind == ToolbarIconKind::TableNextCell)
			drawArrowRight(pixels, 3, 12, 4, editAccent);
		else
			drawArrowLeft(pixels, 3, 12, 4, editAccent);
	}
	else if (kind == ToolbarIconKind::TableInsertRow || kind == ToolbarIconKind::TableDeleteRow)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		drawHighlightedRow(pixels, editAccent);
		if (kind == ToolbarIconKind::TableInsertRow)
			drawIconPlus(pixels, 12, 4, editAccent);
		else
			drawIconMinus(pixels, 12, 4, fitAccent);
	}
	else if (kind == ToolbarIconKind::TableInsertColumn || kind == ToolbarIconKind::TableDeleteColumn)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		drawHighlightedColumn(pixels, editAccent);
		if (kind == ToolbarIconKind::TableInsertColumn)
			drawIconPlus(pixels, 12, 4, editAccent);
		else
			drawIconMinus(pixels, 12, 4, fitAccent);
	}
	else if (kind == ToolbarIconKind::TableNarrowColumn || kind == ToolbarIconKind::TableWidenColumn)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		drawColumnResizeArrows(pixels, fitAccent, kind == ToolbarIconKind::TableWidenColumn);
	}
	else if (kind == ToolbarIconKind::TableMoveRowUp || kind == ToolbarIconKind::TableMoveRowDown)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		drawHighlightedRow(pixels, muted);
		if (kind == ToolbarIconKind::TableMoveRowUp)
			drawArrowUp(pixels, 12, 2, 6, editAccent);
		else
			drawArrowDown(pixels, 12, 2, 6, editAccent);
	}
	else if (kind == ToolbarIconKind::TableMoveColumnLeft || kind == ToolbarIconKind::TableMoveColumnRight)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		drawHighlightedColumn(pixels, muted);
		if (kind == ToolbarIconKind::TableMoveColumnLeft)
			drawArrowLeft(pixels, 3, 12, 4, editAccent);
		else
			drawArrowRight(pixels, 3, 12, 4, editAccent);
	}
	else if (kind == ToolbarIconKind::TableSortAscending || kind == ToolbarIconKind::TableSortDescending)
	{
		drawSortBars(pixels, alignAccent, kind == ToolbarIconKind::TableSortDescending);
	}
	else if (kind == ToolbarIconKind::TableConvertDelimited)
	{
		drawDelimitedDots(pixels, alignAccent);
		drawMiniTable(pixels, grid, muted);
	}
	else if (kind == ToolbarIconKind::TableInsertTable)
	{
		drawMdBadge(pixels, grid);
		drawMiniTable(pixels, grid, muted);
		drawIconPlus(pixels, 12, 4, editAccent);
	}
}

inline ToolbarIconKind toolbarIconKindForCommand(std::size_t commandIndex)
{
	switch (commandIndex)
	{
	case alignCommandIndex: return ToolbarIconKind::TableAlign;
	case autoAlignTableCommandIndex: return ToolbarIconKind::TableAutoAlign;
	case wrapLongCellsCommandIndex: return ToolbarIconKind::TableFitWidth;
	case autoFitTableCommandIndex: return ToolbarIconKind::TableAutoFitWidth;
	case nextCellCommandIndex: return ToolbarIconKind::TableNextCell;
	case previousCellCommandIndex: return ToolbarIconKind::TablePreviousCell;
	case insertRowCommandIndex: return ToolbarIconKind::TableInsertRow;
	case deleteRowCommandIndex: return ToolbarIconKind::TableDeleteRow;
	case insertColumnCommandIndex: return ToolbarIconKind::TableInsertColumn;
	case deleteColumnCommandIndex: return ToolbarIconKind::TableDeleteColumn;
	case narrowColumnCommandIndex: return ToolbarIconKind::TableNarrowColumn;
	case widenColumnCommandIndex: return ToolbarIconKind::TableWidenColumn;
	case moveRowUpCommandIndex: return ToolbarIconKind::TableMoveRowUp;
	case moveRowDownCommandIndex: return ToolbarIconKind::TableMoveRowDown;
	case moveColumnLeftCommandIndex: return ToolbarIconKind::TableMoveColumnLeft;
	case moveColumnRightCommandIndex: return ToolbarIconKind::TableMoveColumnRight;
	case sortRowsAscendingCommandIndex: return ToolbarIconKind::TableSortAscending;
	case sortRowsDescendingCommandIndex: return ToolbarIconKind::TableSortDescending;
	case convertCsvTsvCommandIndex: return ToolbarIconKind::TableConvertDelimited;
	case insertTableCommandIndex: return ToolbarIconKind::TableInsertTable;
	default: return ToolbarIconKind::TableAlign;
	}
}

inline bool commandHasExplicitToolbarIconKind(std::size_t commandIndex)
{
	switch (commandIndex)
	{
	case alignCommandIndex:
	case autoAlignTableCommandIndex:
	case wrapLongCellsCommandIndex:
	case autoFitTableCommandIndex:
	case nextCellCommandIndex:
	case previousCellCommandIndex:
	case insertRowCommandIndex:
	case deleteRowCommandIndex:
	case insertColumnCommandIndex:
	case deleteColumnCommandIndex:
	case narrowColumnCommandIndex:
	case widenColumnCommandIndex:
	case moveRowUpCommandIndex:
	case moveRowDownCommandIndex:
	case moveColumnLeftCommandIndex:
	case moveColumnRightCommandIndex:
	case sortRowsAscendingCommandIndex:
	case sortRowsDescendingCommandIndex:
	case convertCsvTsvCommandIndex:
	case insertTableCommandIndex:
		return true;
	default:
		return false;
	}
}

// Кнопку на панели инструментов получают только четыре основные команды. Остальные
// шестнадцать остаются в меню плагина и на своих горячих клавишах: панель Notepad++ общая
// для всех плагинов, и двадцать кнопок вытесняли с неё всё прочее (issue #11).
inline bool commandHasToolbarButton(std::size_t commandIndex)
{
	switch (commandIndex)
	{
	case alignCommandIndex:
	case autoAlignTableCommandIndex:
	case wrapLongCellsCommandIndex:
	case autoFitTableCommandIndex:
		return true;
	default:
		return false;
	}
}

}
}
