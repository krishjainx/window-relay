# Window Relay

Window Relay is a macOS menu bar app for switching between individual windows and finding open Google Chrome tabs. Two windows from the same app get separate entries.

## Build and run

Requires macOS 14 or later and Xcode Command Line Tools with Swift 6.

```sh
./build.sh
open "build/Window Relay.app"
```

Click the overlapping rectangles in the menu bar to open Window Relay. Quit the running copy before opening a rebuilt app.

| Permission | What it enables |
| --- | --- |
| **Accessibility** | Lists windows and brings the selected window forward. Choose **Grant Accessibility…** in the menu. |
| **Screen & System Audio Recording** | Adds window thumbnails. Choose **Enable Window Previews…** in the menu. |
| **Automation → Google Chrome** | Lets Window Relay read tab titles and URLs, switch to a tab, and close duplicate copies you select. Open search and choose **Enable Chrome Tabs**. |
| **Input Monitoring** | Enable this if Window Relay offers **Open Input Monitoring Settings…** because it couldn’t install its shortcut. |

## Switch windows

- Tap **Option–Tab** or **Command–Tab** to switch to the previous window.
- Hold **Option** or **Command** and tap **Tab** to see and cycle through windows. Keep **Tab** held to cycle at your keyboard’s repeat rate, or add **Shift** to go backward. The arrow keys also move the selection.
- Release the modifier, press **Return**, or click a window to switch. Press **Esc** to cancel.

Windows are ordered by recent use when that history is available. Selecting a minimized window restores it. If a thumbnail is unavailable, Window Relay uses the last thumbnail it captured for that window or the app icon. Windows on other Spaces appear when their apps expose them through Accessibility.

**Use Command–Tab** is on by default. Turn it off in the menu to return that shortcut to the macOS app switcher.

Press **Option–W** to toggle the native Mission Control overview. Turn off **Use Option–W for Mission Control** in the menu to use that key combination in other apps.

## Find a window or Chrome tab

Press **/** while the switcher is open, click **Search**, or choose **Search Windows and Chrome Tabs…** from the menu bar. You can release **Option** or **Command** and keep typing.

| Filter | What you can search |
| --- | --- |
| **All** | Windows and Chrome tabs |
| **Windows** | Window titles and app names |
| **Chrome Tabs** | Open tab titles, URLs, and the titles of their containing windows |

Changing the filter keeps the query. Each row is labeled **Window** or **Chrome Tab**. A Chrome window and its active tab can have identical titles and appear as two separate results. Searching for a Chrome window title can also match other tabs in that window.

Use **↑** or **↓**, then **Return**, or click a result. A Chrome tab result brings its browser window forward and selects that tab.

### Close duplicate Chrome tabs

In **All** or **Chrome Tabs**, click **Review Duplicates** when it appears in the search footer. Each group contains tabs with the same exact HTTP or HTTPS address in one Chrome window. Uncheck any groups you want to keep, then click **Close Selected Copies**. Window Relay keeps the first tab in each selected group and skips any currently selected tab. It refreshes the tab count after closing copies.

### What the counts mean

- **Open windows** is the number of windows Window Relay found, including windows from apps other than Chrome.
- **Chrome tabs** is the total number of tabs Chrome exposes to Window Relay across its windows. Click the total to clear the query and show all Chrome tabs.
- **78 tabs** on a Chrome tab result means 78 tabs in that one Chrome window, including the matching tab. Typing a query does not change that count.
- **Matches** is the number of results for the current query and filter.

## How it gets the data

Window Relay uses macOS Accessibility to list and focus windows, and ScreenCaptureKit for previews. It reads the Chrome tab list through macOS Automation each time search opens. Thumbnails and tab search data are held in memory. Chrome’s `chrome://discards/` diagnostic page also lists internal browser pages, so its highest Utility Rank can be higher than the tab total here.

## License

[MIT](LICENSE)
