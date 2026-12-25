-- lua/plugins/lsp.lua
return {
  {
    "neovim/nvim-lspconfig",
    dependencies = { "hrsh7th/cmp-nvim-lsp" },
    config = function()
      local capabilities = require("cmp_nvim_lsp").default_capabilities()

      -- Keybindings on LSP attach
      vim.api.nvim_create_autocmd("LspAttach", {
        callback = function(event)
          local map = function(keys, func, desc)
            vim.keymap.set("n", keys, func, { buffer = event.buf, desc = "LSP: " .. desc })
          end

          map("gd", vim.lsp.buf.definition, "Goto Definition")
          map("K", vim.lsp.buf.hover, "Hover Documentation")
          map("<leader>rn", vim.lsp.buf.rename, "Rename Symbol")
          map("<leader>ca", vim.lsp.buf.code_action, "Code Action")
          map("<leader>lf", function()
            vim.lsp.buf.format({ async = true })
          end, "Format Buffer")
          map("<leader>d", vim.diagnostic.open_float, "Show Diagnostic")
          map("[d", vim.diagnostic.goto_prev, "Previous Diagnostic")
          map("]d", vim.diagnostic.goto_next, "Next Diagnostic")
        end,
      })

      -- Configure Diagnostics Display (Default Minimalist Style)
      vim.diagnostic.config({
        virtual_text = false,
        signs = true,
        underline = true,
        severity_sort = true,
      })

      -- Nix Language Server
      vim.lsp.config.nil_ls = {
        capabilities = capabilities,
      }
      vim.lsp.enable("nil_ls")

      -- Lua Language Server
      vim.lsp.config.lua_ls = {
        capabilities = capabilities,
        settings = {
          Lua = {
            diagnostics = { globals = { "vim" } },
            workspace = { checkThirdParty = false },
          },
        },
      }
      vim.lsp.enable("lua_ls")

      -- Rust Language Server
      vim.lsp.config.rust_analyzer = {
        capabilities = capabilities,
        settings = {
          ["rust-analyzer"] = {
            check = {
              command = "clippy",
            },
            cargo = {
              allFeatures = true,
            },
          },
        },
      }
      vim.lsp.enable("rust_analyzer")

      -- OpenTofu Language Server (HCL / Terraform / OpenTofu)
      vim.lsp.config.tofu_ls = {
        capabilities = capabilities,
        filetypes = { "opentofu", "opentofu-vars", "terraform", "terraform-vars" },
        root_markers = { ".terraform", ".git" },
      }
      vim.lsp.enable("tofu_ls")
    end,
  }
}
