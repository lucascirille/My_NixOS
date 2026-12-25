return {
  {
    "nvim-treesitter/nvim-treesitter",
    build = ":TSUpdate",
    config = function()
      require("nvim-treesitter.config").setup({
        -- ADDED: "yaml", "rust", "ron", "toml", "hcl", "terraform"
        ensure_installed = {
          "lua",
          "nix",
          "bash",
          "markdown",
          "markdown_inline",
          "c",
          "vim",
          "vimdoc",
          "yaml",
          "rust",
          "ron",
          "toml",
          "hcl",
          "terraform",
        },
        highlight = { enable = true },
      })

      -- Reutiliza el parser AST de terraform para archivos OpenTofu y .tfvars
      vim.treesitter.language.register("terraform", "opentofu")
      vim.treesitter.language.register("terraform", "opentofu-vars")
      vim.treesitter.language.register("terraform", "terraform-vars")
    end,
  }
}
