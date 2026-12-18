// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 krotname
//
// macOS port of the upstream PluginSettings.cpp: the same interface, keys
// ([Warnings] HideWordWrapAutoFitWarning, [AutoFormat] AutoFit/AutoAlign)
// and caching semantics, with Get/WritePrivateProfileString replaced by a
// small section-aware INI reader/writer (unknown lines are preserved, like
// the Windows API does). The std::wstring paths of the shared interface
// carry UTF-8 code units widened per character, see pathFromWide().
//
// nativeLangFileNameFromDisk() - the Windows build's fallback that reads
// %APPDATA%\Notepad++\nativeLang.xml - lives in MarkdownTableEditor.mm on
// macOS: the host keeps its UI language in the application defaults, which
// only Objective-C++ can read.

#include "PluginSettings.h"

#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>
#include <sys/stat.h>
#include <vector>

namespace MarkdownTablePlugin
{
namespace
{
std::string pathFromWide(const std::wstring &path)
{
	std::string narrow;
	narrow.reserve(path.size());
	for (std::size_t i = 0; i < path.size(); ++i)
		narrow.push_back(static_cast<char>(path[i] & 0xFF));
	return narrow;
}

std::string trimmed(const std::string &text)
{
	std::size_t first = 0;
	while (first < text.size() && (text[first] == ' ' || text[first] == '\t' || text[first] == '\r'))
		++first;
	std::size_t last = text.size();
	while (last > first && (text[last - 1] == ' ' || text[last - 1] == '\t' || text[last - 1] == '\r'))
		--last;
	return text.substr(first, last - first);
}

std::vector<std::string> readLines(const std::string &path)
{
	std::vector<std::string> lines;
	std::ifstream input(path.c_str(), std::ios::in | std::ios::binary);
	if (!input)
		return lines;
	std::string line;
	while (std::getline(input, line))
	{
		if (!line.empty() && line[line.size() - 1] == '\r')
			line.erase(line.size() - 1);
		lines.push_back(line);
	}
	return lines;
}

int readProfileInt(const std::wstring &widePath, const std::string &section, const std::string &key, int fallback)
{
	const std::vector<std::string> lines = readLines(pathFromWide(widePath));
	std::string currentSection;
	for (std::size_t i = 0; i < lines.size(); ++i)
	{
		const std::string line = trimmed(lines[i]);
		if (line.size() >= 2 && line[0] == '[' && line[line.size() - 1] == ']')
		{
			currentSection = line.substr(1, line.size() - 2);
			continue;
		}
		if (currentSection != section)
			continue;
		const std::size_t equals = line.find('=');
		if (equals == std::string::npos || trimmed(line.substr(0, equals)) != key)
			continue;
		return std::atoi(trimmed(line.substr(equals + 1)).c_str());
	}
	return fallback;
}

bool writeProfileValues(const std::wstring &widePath, const std::string &section,
	const std::vector<std::pair<std::string, std::string>> &values)
{
	const std::string path = pathFromWide(widePath);
	std::vector<std::string> lines = readLines(path);

	// Locate (or append) the section, then update or append each key inside
	// it - the same merge behaviour as WritePrivateProfileString.
	std::size_t sectionStart = lines.size();
	std::size_t sectionEnd = lines.size();
	bool sectionFound = false;
	std::string currentSection;
	for (std::size_t i = 0; i < lines.size(); ++i)
	{
		const std::string line = trimmed(lines[i]);
		if (line.size() >= 2 && line[0] == '[' && line[line.size() - 1] == ']')
		{
			if (sectionFound)
			{
				sectionEnd = i;
				break;
			}
			currentSection = line.substr(1, line.size() - 2);
			if (currentSection == section)
			{
				sectionFound = true;
				sectionStart = i + 1;
				sectionEnd = lines.size();
			}
		}
	}
	if (!sectionFound)
	{
		lines.push_back("[" + section + "]");
		sectionStart = lines.size();
		sectionEnd = lines.size();
	}

	for (std::size_t v = 0; v < values.size(); ++v)
	{
		const std::string row = values[v].first + "=" + values[v].second;
		bool replaced = false;
		for (std::size_t i = sectionStart; i < sectionEnd; ++i)
		{
			const std::string line = trimmed(lines[i]);
			const std::size_t equals = line.find('=');
			if (equals != std::string::npos && trimmed(line.substr(0, equals)) == values[v].first)
			{
				lines[i] = row;
				replaced = true;
				break;
			}
		}
		if (!replaced)
		{
			lines.insert(lines.begin() + static_cast<std::ptrdiff_t>(sectionEnd), row);
			++sectionEnd;
		}
	}

	std::ostringstream text;
	for (std::size_t i = 0; i < lines.size(); ++i)
		text << lines[i] << "\n";
	std::ofstream output(path.c_str(), std::ios::out | std::ios::binary | std::ios::trunc);
	if (!output)
		return false;
	output << text.str();
	return static_cast<bool>(output);
}
}

bool PluginSettings::wordWrapAutoFitWarningSuppressed(const std::wstring &path)
{
	if (!warningLoaded_ && !path.empty())
	{
		warningSuppressed_ = readProfileInt(path, "Warnings", "HideWordWrapAutoFitWarning", 0) != 0;
		warningLoaded_ = true;
	}
	return warningSuppressed_;
}

void PluginSettings::setWordWrapAutoFitWarningSuppressed(const std::wstring &path, bool suppressed)
{
	warningSuppressed_ = suppressed;
	warningLoaded_ = true;
	if (!path.empty())
		writeProfileValues(path, "Warnings",
			{ { "HideWordWrapAutoFitWarning", suppressed ? "1" : "0" } });
}

bool PluginSettings::autoFitEnabled(const std::wstring &path) const
{
	return !path.empty() && readProfileInt(path, "AutoFormat", "AutoFit", 0) != 0;
}

bool PluginSettings::autoAlignEnabled(const std::wstring &path) const
{
	return !path.empty() && readProfileInt(path, "AutoFormat", "AutoAlign", 0) != 0;
}

bool PluginSettings::setAutoFormatEnabled(const std::wstring &path, bool autoFit, bool autoAlign)
{
	if (path.empty())
		return false;
	const std::size_t separator = path.find_last_of(L"\\/");
	if (separator == std::wstring::npos)
		return false; // Require the absolute path provided by the host.
	const std::string directory = pathFromWide(path.substr(0, separator));
	struct stat info;
	if (stat(directory.c_str(), &info) != 0 || !S_ISDIR(info.st_mode))
	{
		if (mkdir(directory.c_str(), 0755) != 0)
			return false;
	}
	return writeProfileValues(path, "AutoFormat",
		{ { "AutoFit", autoFit ? "1" : "0" }, { "AutoAlign", autoAlign ? "1" : "0" } });
}

bool PluginSettings::toolbarButtonEnabled(const std::wstring &path, const std::string &key, bool fallback) const
{
	return path.empty() ? fallback : readProfileInt(path, "Toolbar", key, fallback ? 1 : 0) != 0;
}

bool PluginSettings::setToolbarButtons(const std::wstring &path, const std::vector<std::pair<std::string, bool>> &buttons)
{
	if (path.empty())
		return false;
	std::vector<std::pair<std::string, std::string>> values;
	values.reserve(buttons.size());
	for (std::size_t i = 0; i < buttons.size(); ++i)
		values.push_back({ buttons[i].first, buttons[i].second ? "1" : "0" });
	return writeProfileValues(path, "Toolbar", values);
}

std::string extractNativeLangFileName(const std::string &text)
{
	const std::string marker = "filename=\"";
	const std::size_t start = text.find(marker);
	if (start == std::string::npos)
		return std::string();

	const std::size_t valueStart = start + marker.size();
	const std::size_t valueEnd = text.find('"', valueStart);
	if (valueEnd == std::string::npos || valueEnd <= valueStart)
		return std::string();

	return text.substr(valueStart, valueEnd - valueStart);
}
}
