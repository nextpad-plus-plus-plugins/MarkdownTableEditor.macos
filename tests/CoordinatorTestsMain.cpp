// SPDX-License-Identifier: GPL-3.0-or-later
// macOS port addition: a main() for the upstream coordinator suite (the
// Windows build runs it from its own vcxproj harness).

#include "AutoFormatCoordinatorTests.h"

#include <cstdio>

int main()
{
	const int failures = runAutoFormatCoordinatorTests();
	if (failures != 0) {
		std::fprintf(stderr, "%d coordinator test(s) failed\n", failures);
		return 1;
	}
	std::printf("Coordinator tests passed\n");
	return 0;
}
