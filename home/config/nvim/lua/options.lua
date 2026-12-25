-- lua/options.lua
vim.g.mapleader = " "
vim.g.maplocalleader = " "
vim.g.vimtex_quickfix_mode = 2

-- keybindings
-- Window navigation shortcuts
vim.keymap.set("n", "<C-h>", "<C-w><C-h>", { desc = "Move focus to the left window" })
vim.keymap.set("n", "<C-j>", "<C-w><C-j>", { desc = "Move focus to the lower window" })
vim.keymap.set("n", "<C-k>", "<C-w><C-k>", { desc = "Move focus to the upper window" })
vim.keymap.set("n", "<C-l>", "<C-w><C-l>", { desc = "Move focus to the right window" })

local opt = vim.opt
opt.number = true
opt.relativenumber = true
opt.clipboard = "unnamedplus"
opt.tabstop = 2
opt.shiftwidth = 2
opt.expandtab = true
opt.smartindent = true
opt.ignorecase = true
opt.smartcase = true
opt.termguicolors = true
opt.signcolumn = "yes"
opt.updatetime = 250
opt.timeoutlen = 300
opt.undofile = true
opt.conceallevel = 2
opt.concealcursor = ""

-- Detección explícita de filetypes OpenTofu / Terraform (evita que `.tf` se detecte como TinyFugue)
vim.filetype.add({
  extension = {
    tf = "terraform",
    tfvars = "terraform-vars",
    tofu = "opentofu",
  },
  pattern = {
    [".*%.tofu%.tfvars"] = "opentofu-vars",
  },
})
