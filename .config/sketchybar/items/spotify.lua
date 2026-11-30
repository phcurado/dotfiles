local colors = require("colors")
local settings = require("settings")

sbar.add("event", "spotify_change", "com.spotify.client.PlaybackStateChanged")

local spotify = sbar.add("item", "spotify", {
  position = "center",
  drawing = false,
  updates = "on",
  update_freq = 30,
  icon = {
    string = "􁁒",
    color = colors.green,
    font = { family = settings.font.text, style = settings.font.style_map["Regular"], size = 16.0 },
    padding_right = 8,
  },
  label = {
    max_chars = 35,
    font = { family = settings.font.text, style = settings.font.style_map["Semibold"], size = 13.0 },
  },
  click_script = "open -a 'Spotify'",
})

spotify:subscribe({ "spotify_change", "routine", "forced", "system_woke" }, function()
  sbar.exec([[osascript -e 'tell application "System Events" to (name of processes) contains "Spotify"']],
    function(running)
      if not running:match("true") then
        spotify:set({ drawing = false })
        return
      end
      sbar.exec(
        [[osascript -e 'tell application "Spotify" to (get name of current track) & "  —  " & (get artist of current track)' 2>/dev/null]],
        function(track)
          track = track:gsub("%s+$", "")
          if track == "" then
            spotify:set({ drawing = false })
          else
            spotify:set({ drawing = true, label = track })
          end
        end)
    end)
end)
