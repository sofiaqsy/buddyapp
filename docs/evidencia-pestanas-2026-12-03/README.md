# Tab navigation: architecture, the Comunidad bug, and evidence (3 Dec 2026)

Decision (Keyla, 3 Dec 2026): keep the native pager. No custom DragGesture pager.

## How tab navigation works

```
ContentView
  TabPager (private, ContentView.swift)      ScrollView(.horizontal) + .scrollTargetBehavior(.paging)
    tabPage-0  InicioView    NavigationStack + its own navPath
    tabPage-1  CommunityView
    tabPage-2  ConexionesView
    tabPage-3  YoView        NavigationStack + its own navPath
  GlassTabBar (floating capsule)
```

| Piece | Where | Role |
|---|---|---|
| `AppRouter.selectedTab` | App/AppRouter.swift | The only selected-tab state. |
| `TabPager.position` | ContentView.swift | `scrollPosition(id:)`: shows where the scroll is, not which tab is selected. |
| `TabJump.shared.target` | ContentView.swift | A tab bar tap goes straight to the pager, without redrawing everything through `selectedTab`. |
| `TabPagerProgress.shared.progress` | ContentView.swift | The page actually on screen, measured from the scroll (iOS 18+). Moves the bar's highlight. |
| `commit` task | ContentView.swift | After the scroll stops (380 ms), copies `position` into `selectedTab`. A newer scroll cancels it, so the newest choice wins. |
| `AppRouter.tabDepth` | App/AppRouter.swift | How many screens are pushed on each tab. While one is open, `scrollDisabled(locked)` stops swiping between tabs (the back swipe wins). It is not used to block taps. |

Life of a tap: tap → `TabJump` → `move(to:)` → `scroll(to:)` sets `position` (with animation for a next-door tab, without animation for a far tab) → the paging scroll moves → `onChange(position)` → `commit` → `selectedTab`.

Who owns each gesture: UIKit decides, because every piece is a native scroll view.
- Up and down: each tab's ScrollView.
- Sideways on a carousel: the carousel (it never changes the tab).
- Sideways anywhere else: the pager.
- Back swipe: NavigationStack (the pager is locked while a screen is open).
- Photo viewer: its own drag (PhotoDismissPhysics).

Each tab keeps its scroll, data, searches and navigation path, because pages are built once and stay alive (`built`).

## Root cause of the Comunidad bug

After coming back from a pushed screen, an animated paging scroll could be cut off before it moved. `position` still held the new tab, so the screen showed Inicio while `position == .trips`. `move(to:)` started with `guard position != tab else { return }`, so every later tap on Comunidad was thrown away. Swiping still worked, because a swipe resets `position` from the real scroll. Yo still worked, because a far tab uses a different value.

Fix: `move(to:)` compares the tapped tab with `visiblePage` (the page on screen). If `position` says that tab but the screen shows another one, it clears `position` and scrolls again on the next run of the main loop. The far/near choice also uses `visiblePage`. On iOS 17 `visiblePage` falls back to `position`, so the old behavior stays.

## Tests

`BuddyAppUITests/TabPagerUITests.swift`. Each test checks which page is actually on screen (`tabPage-N` with its left edge at 0), not which button is highlighted.

| Test | Covers |
|---|---|
| test_tapEveryTab_inBothOrders | Every tab, next-door and far, in both directions |
| test_tapCurrentTab_staysOnIt | Tapping the tab you are on |
| test_backFromPlace_thenComunidad_responds_repeatedly | The bug: open a place, go back, Comunidad, 3 rounds |
| test_backFromPlace_immediateComunidad_neverSticks | Comunidad tapped right after back; a second tap must always work |
| test_rapidTaps_lastOneWins | Fast taps: the last tap wins |
| test_swipeBetweenTabs_andBoundaries | Swipe both ways, no movement past the first tab, the bar works after swiping |

Run on the iPhone 17 Pro simulator, 3 Dec 2026, all passing:
- TabPagerUITests 6/6
- SwipeBackUITests 1/1 (back swipe)
- StoryViewerUITests 2/2 (photo viewer swipes)
- PhotoDismissPhysicsTests 3/3

Video: `pestanas-pruebas-small.mp4` (5 MB) is the full recorded run.

Not covered: iOS 17 (the simulator runs iOS 18+), frame rate under Instruments, a real iPhone.
