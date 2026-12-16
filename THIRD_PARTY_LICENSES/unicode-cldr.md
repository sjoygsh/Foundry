# Unicode CLDR

- **Version:** CLDR 49 (released 2026-10-22, tag `release-49`)
- **Upstream:** https://cldr.unicode.org/
- **License:** Unicode-3.0
- **Distribution:** distributed, in the base content package's `foundry:locale` records
- **Location in tree:** `content/core/locales.fdt`
- **Why we depend on it:** A language's plural rules, its sample numbers and its number symbols are CLDR's
  data, copied into `foundry:locale` records rather than hand-written (ADR-0099). No CLDR code
  is used: Foundry parses and evaluates the rules itself, in `engine/src/locale`.
- **Modifications:** Data only, rewritten as `.fdt`: for each shipped locale (`en`, `pl`), the
  cardinal rules from `common/supplemental/plurals.xml`, the ordinal rules from
  `common/supplemental/ordinals.xml`, each split into rule and samples, and the `latn`
  decimal and group symbols, grouping size and `minimumGroupingDigits` from
  `common/main/<tag>.xml` and its parents. A mod that adds a language (the court's `kartuli`)
  carries its own record and its own notice.

## License text

UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
