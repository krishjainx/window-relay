# Window Relay

Option–Tab and Command–Tab for switching windows on macOS. Each window gets its own tile, so two windows from the same app appear separately. Windows are ordered by recent use.

## Build and run

Requires macOS 14 or later and Xcode Command Line Tools.

```sh
./build.sh
open "build/Window Relay.app"
```

Click the overlapping rectangles in the menu bar. Choose **Grant Accessibility…** to let Window Relay switch windows, then **Enable Window Previews…** to allow screen recording for thumbnails. If the menu offers **Open Input Monitoring Settings…**, enable Window Relay there too. Reopen the app if macOS asks.

## Shortcuts

- Tap **Option–Tab** or **Command–Tab** to switch to the previous window.
- Hold **Option** or **Command** and tap **Tab** to open and cycle through the previews. Keep **Tab** held to cycle at your keyboard’s key-repeat speed. Release **Tab** to pause. Add **Shift** to go backward, or use the arrow keys.
- Release the modifier you started with, press **Return**, or click a tile to switch. Press **Esc** to cancel.

To return Command–Tab to the macOS app switcher, turn off **Use Command–Tab** in the Window Relay menu bar menu.

Selecting a minimized window restores it. When macOS can’t capture a window, the tile uses its last available thumbnail or the app icon. Thumbnails stay in memory until the app quits. Windows on other Spaces appear when their apps expose them through Accessibility.

## Search

Press **/** while the picker is open, click **Search** in the picker, or choose **Search Windows and Chrome Tabs…** from the menu bar. Search stays open after you release **Option** or **Command**. Type a window title, app name, Chrome tab title, or URL. Press **↑** or **↓** to choose a result and **Return** to switch.

Use **All**, **Windows**, or **Chrome Tabs** to choose what to search. Changing the filter keeps your query. Each result is labeled **Window** or **Chrome Tab**. Click the Chrome tab total to clear the query and show all Chrome tabs. Each tab result also shows how many tabs share its Chrome window.

The first time you want tabs in the results, open Chrome and click **Enable Chrome Tabs** in search. Allow Window Relay to control Google Chrome when macOS asks. Selecting a tab brings its Chrome window forward and activates that tab. Tab titles and URLs are read when you open search and kept in memory for that search session.
