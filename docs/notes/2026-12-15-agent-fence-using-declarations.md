## 2026-12-15, Agent code fences (Apple): `using` declarations match cells (#1163)

The last item of #1163. In a cell, `@lezer/javascript` (JS and TS dialects alike) tags `using` and `await` as keywords and the bound name as `t.definition(t.variableName)`. Checked with `classHighlighter` on the cell side:

- `using r = res();`, `await using r = res();`, `for (using x of xs) {}`, `for (await using x of xs) {}` and `for (using x in xs) {}`: `using` and `await` are keywords, `r` / `x` a definition.
- `using(x)`, `using = 1`, `using.foo`, `let using = 1` (here `using` is a definition), `x.using = 1` (a property), `for (using of xs)` and `await using(x)`: `using` is a plain name, no keyword. Inside strings, template literals and comments it is text.
- Lezer also matches a second declarator (`using r = 1, s = 2` defines `s`), a type annotation (`using r: Res = res()`, `await using r: (a: number) => T = f()`), a bare `using x` with no initializer, and `using\nr = 1` across a newline. The fence handles the first two; the last two it leaves plain.

Neither pinned grammar parses `using` (tree-sitter-javascript 0.23.1 pinned because 0.25's scanner doesn't link under Xcode; tree-sitter-typescript 0.23.2 is its latest release), and TypeScript fences have no release that does even after bumping JavaScript. So `AgentCodeHighlighter.addingUsingDeclarations(to:code:)` runs after the tree-sitter pass on JS, TS and TSX fences:

- A regex finds `[await] using <name> =` (also `<name>: T =`, and `of` / `in` after the name in a `for` head only), not preceded by `.` or a name character, at the start of the code or a line, after `;` / `{` / `}`, or right after `for (` / `for await (` (the head may break after the `(`). A scan from the `:` finds the annotation's `=`, outside `()`, `[]`, `{}` and `<>`, so `() => T`, `Map<A, B>` and `{a: B}` don't end it, and a `;` or newline first means no initializer, so no match.
- Further declarators: the initializer is scanned to its `;` or unbracketed newline (one after a `,` continues) for a `,` outside `()`, `[]`, `{}`, strings, templates and comments, followed by `name =` or `name: T =`; each such name gets a `definition` span. A generic call's comma (`f<A, B>(x)`) is not told from a top-level one, but `B>` is not a declarator, so it stays plain.
- In JavaScript and TSX fences (which parse JSX) a match whose preceding non-space character is a tag's `>` is JSX text and skipped; a TypeScript fence has no JSX, so `type T = U<V>` followed by a line `using x = 1` still matches there.
- A match whose `using` lies inside a capture named `string*`, `comment*`, `escape*` or `regex*` is skipped, so strings, templates and comments are untouched.
- The `await`, `using` and name tokens get `keyword`, `keyword` and `definition` spans. The grammar's own spans for those tokens (an assignment's `variable`, a call's `function.call`, an error node's captures) are removed first, so the old colors are replaced, not layered.

Tests: `testUsingDeclarationsAreKeywordsAndDefinitionsLikeCells`, `testUsingWithoutADeclarationStaysAPlainName` (both in TypeScript and JavaScript fences), `testUsingDeclarationsWithTypeAnnotationsAndLaterDeclarators` (TypeScript and TSX), `testUsingInJSXTextIsNotADeclaration` and `testUsingDeclarationSpansReplaceTheGrammarsCaptures`. They run on the macOS CI runner; Swift can't be built in the container where this was written. No doc describes fence highlighting at this level, so no Unreleased note.

Commands: `npm ci`, `npm run check`, `npm test`.
