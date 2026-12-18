//! Foundry `locale` — layer L2. Depends on `core` and `data`.
//!
//! **Strings are content, formatted for a language that is content too** (ADR-0099,
//! `docs/design/localization.md` §3). A language is a `foundry:locale` record: its tag, its
//! name, CLDR's plural rules and its number symbols. This module owns that record's meaning, as
//! `input` owns its actions'. It draws nothing, reads no device and keeps no clock.
//!
//! **Presentation only (I9).** No simulation reads a string or a plural category. A tick that
//! branched on one would make the game play differently in Polish, so changing language never
//! touches a replay.
//!
//! - `data` for the records. Not `platform`: the OS's preferred languages are read by `app`
//!   (Step 4) and handed in as values. Not `app`, because `author` registers these records and
//!   refuses a bad one at its line, and cannot see `app`.
//!
//! - `plural` (Step 2): CLDR's rule syntax, parsed and evaluated, the operands of a number as
//!   written, and CLDR's sample lists;
//! - `tag` (Step 2): BCP 47 tags, checked for shape;
//! - `schemas`: `foundry:locale`, decoded and checked against its own samples (Step 2), and
//!   `foundry:string_table`, its tag, keys and messages checked (Step 3);
//! - `number` (Step 3): numbers in a locale's symbols, and their operands from their digits;
//! - `message` (Step 3): the ICU MessageFormat subset, checked and formatted with no
//!   allocation, and the pseudo-locale's transform;
//! - `strings` (Step 3): every language and table in the merged store, the chain a choice of
//!   language makes of them, lookup, formatting and the report.
//!
//! Choosing a language from a preference and the OS's list is `app`'s (Step 4).

pub const message = @import("message.zig");
pub const number = @import("number.zig");
pub const plural = @import("plural.zig");
pub const schemas = @import("schemas.zig");
pub const strings = @import("strings.zig");
pub const tag = @import("tag.zig");

pub const Arg = message.Arg;
pub const Category = plural.Category;
pub const Chain = strings.Chain;
pub const Domain = strings.Domain;
pub const Locale = schemas.Locale;
pub const Operands = plural.Operands;
pub const Rule = plural.Rule;
pub const Rules = plural.Rules;
pub const Strings = strings.Strings;

test {
    _ = message;
    _ = number;
    _ = plural;
    _ = schemas;
    _ = strings;
    _ = tag;
}
