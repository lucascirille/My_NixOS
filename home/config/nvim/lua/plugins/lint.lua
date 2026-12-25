-- lua/plugins/lint.lua
return {
  {
    "mfussenegger/nvim-lint",
    event = { "BufReadPost", "BufWritePost", "InsertLeave" },
    config = function()
      local lint = require("lint")

      lint.linters_by_ft = {
        terraform = { "tflint" },
        opentofu = { "tflint" },
      }

      vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "InsertLeave" }, {
        group = vim.api.nvim_create_augroup("OpenTofuLint", { clear = true }),
        callback = function()
          local ft = vim.bo.filetype
          if (ft == "terraform" or ft == "opentofu") and vim.fn.executable("tflint") == 1 then
            lint.try_lint()
          end
        end,
      })
    end,
  },
}
