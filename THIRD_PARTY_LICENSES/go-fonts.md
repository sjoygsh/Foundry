# Go fonts

- **Version:** golang.org/x/image v0.23.0, font/gofont/ttfs (Go-Regular.ttf sha256
  197d9f3703b4c00af609178876a8d73e396f64fe438b2c871778566632374be3)
- **Upstream:** https://github.com/golang/image/tree/v0.23.0/font/gofont/ttfs
- **License:** BSD-3-Clause
- **Distribution:** distributed, since M43 Step 6: Go Regular is the court's body font, compiled
  into its package's `fonts/body.ffnt`; since M48 Step 13 sandbox3d's the same, for mods' panels;
  since M50 the belfry's body font, compiled the same way;
  before that, test data for the font compiler (Step 1)
- **Location in tree:** engine/src/asset/testdata/fonts/Go-Regular.ttf, and the same bytes as
  samples/court/content/fonts/body.ttf, samples/sandbox3d/content/fonts/body.ttf and
  samples/belfry/content/fonts/body.ttf
- **Why we depend on it:** ADR-0094's compiler and rasterizer are tested on a real TrueType font,
  and the court's and the belfry's screens and sandbox3d's mod panels are drawn in it; the Go fonts are among the few good ones under a
  licence ADR-0016 lists.
- **Modifications:** none
- **Copyright:** 2016 Bigelow & Holmes Inc.

## License text

Copyright (c) 2016 Bigelow & Holmes Inc.. All rights reserved.

Distribution of this font is governed by the following license. If you do not
agree to this license, including the disclaimer, do not distribute or modify
this font.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

	* Redistributions of source code must retain the above copyright notice,
	  this list of conditions and the following disclaimer.

	* Redistributions in binary form must reproduce the above copyright notice,
	  this list of conditions and the following disclaimer in the documentation
	  and/or other materials provided with the distribution.

	* Neither the name of Google Inc. nor the names of its contributors may be
	  used to endorse or promote products derived from this software without
	  specific prior written permission.

DISCLAIMER: THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
