'' Project: FreeBASIC compiler - mathematical catalogue inputs
'' File: tooling/semantic-math-catalog-names.bi
'' Private implementation include for semantic-macros.bas.
'' Purpose: Supply the reviewed query names without guessing source identifiers.
'' Responsibilities: Keep the query names in the ordinal order of version 1.
'' This file intentionally does NOT assume a named macro exists.
#ifndef __FB_SEMANTIC_MATH_CATALOG_NAMES_BI__
#define __FB_SEMANTIC_MATH_CATALOG_NAMES_BI__
'' The reader uses the ordinal as the key. A change in order or length
'' requires a new version of visible-math-catalog-inputs.
private dim shared as const zstring const ptr math_catalog_names(0 to ...) => _
	{ _
		@"M_E", @"M_1_PI", @"M_SQRT1_2", @"M_2_PI", _
		@"M_2_SQRTPI", @"M_PI_2", @"M_PI_3", @"M_PI_4", _
		@"M_PI_6", @"M_PI_8", @"M_LN2", @"M_LN10", _
		@"M_LOG2_10", @"M_LOG2E", @"M_LOG10_2", @"M_LOG10E", _
		@"M_PI", @"M_SQRT2", @"M_TAU", @"M_EULER_GAMMA", _
		@"M_PHI" _
	}
#assert ubound(math_catalog_names) + 1 = 21
#endif
'' end of tooling/semantic-math-catalog-names.bi
