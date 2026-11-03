-- Rex reads Ghostty theme files, so it shares the themes in ghostty/.config/ghostty/themes
local themes = os.getenv("HOME") .. "/.config/ghostty/themes/"
local light, dark = "tokyo-city-light", "gruvbox-dark-hard"

rex.action{
  name = "dotfiles_theme_import",
  title = "Import Dotfiles Themes",
  category = "Appearance",
  description = "Imports the light and dark Ghostty themes from the dotfiles",
  run = function()
    rex.client.queue("client.theme.import", { path = themes .. dark })
    rex.client.queue("client.theme.import", { path = themes .. light })
  end,
}

rex.action{
  name = "dotfiles_theme_light",
  title = "Light Theme (" .. light .. ")",
  category = "Appearance",
  run = function()
    rex.client.queue("client.appearance.switch_mode", { mode = "light" })
    rex.client.queue("client.theme.change", { name = light })
  end,
}

rex.action{
  name = "dotfiles_theme_dark",
  title = "Dark Theme (" .. dark .. ")",
  category = "Appearance",
  run = function()
    rex.client.queue("client.appearance.switch_mode", { mode = "dark" })
    rex.client.queue("client.theme.change", { name = dark })
  end,
}
