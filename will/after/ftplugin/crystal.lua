-- will.lsp only maps this where an LSP attaches
vim.keymap.set("n", "gf", function() require("will.format").format() end, { buffer = true, desc = "Format file" })
