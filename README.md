<div align="center">

# portfile-ts-mode

![GitHub License](https://badgen.net/github/license/judaew/portfile-ts-mode)
![Github Tag](https://badgen.net/github/tag/judaew/portfile-ts-mode)

</div>

A tree-sitter-based major mode for editing [MacPorts](https://www.macports.org/)
Portfiles, using Emacs's built-in tree-sitter support.

![portfile-ts-mode](https://github.com/user-attachments/assets/3043ec8c-6636-4a9f-a250-0160e1fabebc)

Parser: [tree-sitter-portfile](https://github.com/judaew/tree-sitter-portfile)

## Features

- Syntax highlighting (tree-sitter-based)
- Indentation and alignment (command arguments to column 20)
- Completion for options (built-in and PortGroups)
- Syntax-aware navigation and outline support
- Comment handling, clickable URLs

This package is only the Emacs editing experience. Running MacPorts
actions — livecheck, portspec queue, bump, build/install phases,
commit — lives in the separate
[dryport](https://github.com/judaew/dryport) TUI, which embeds its
own editor with the same tree-sitter highlighting.

## Installation

**Requirements:** Emacs 30.1 or newer with tree-sitter support, plus
git and a C compiler to build the grammar.

**Elpaca:**

```emacs-lisp
(use-package portfile-ts-mode
   :ensure (:host github :repo "judaew/portfile-ts-mode"
                  :files ("*.el" "portfile-language.json")))
```

**Manual:**

Clone this repository into your `load-path` and make sure
`portfile-ts-mode.el` and `portfile-language.json` are available in
the same directory.

## Usage

`portfile-ts-mode` is automatically enabled for files named `Portfile` and
can also be enabled with `M-x portfile-ts-mode`.

### Completion

Completion candidates are generated from `portfile-language.json` and
include:

- Portfile options including options provided by PortGroups
- Phases and pre-/post- phase hooks
- Built-in Tcl and MacPorts commands

The mode integrates with Emacs's standard `completion-at-point-functions`,
so completion works with built-in completion and packages such as Corfu.
Company can use it's `company-capf` backend

### Indentation

Blocks indent by `portfile-ts-indent-offset` (default 4), and the
value of a top-level Portfile option aligns to
`portfile-ts-argument-indent-offset` (default column 20);
continuation lines follow the same convention. `TAB` indents the
current line or aligns command arguments, and `indent-region`
reindents a whole region the same way.

### MacPorts operations outside Emacs

Build, install, livecheck, queueing, bumping and committing ports are
not part of this package anymore; use
[dryport](https://github.com/judaew/dryport) for those workflows.
