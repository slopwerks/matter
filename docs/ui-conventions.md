# UI conventions

This file records the decisions behind the two visual themes, so a later change
does not have to re-litigate them. It describes what the code already does.
Where a rule has a reason, the reason is here rather than in a commit message.

Matter draws the same widgets in two skins. `AppThemeStyle` selects new-skeuomorphic
(`NeuColors` shadows and depth) or Material (M3 `ColorScheme` fills). Business
logic and state are shared. Material uses its own adaptive shell; Neu keeps its
mobile navigation and draggable desktop columns. Presentation components branch
through `context.isMaterial`; new value-only styling consumes `context.tokens`.
The M0 foundation is `AppDesignTokens` in `lib/theme/tokens/`, mounted by both
builders. It supplies spacing, radii, surfaces, title styles and motion parameters;
consumer migration is separate work. Missing tokens are a theme setup error, not
a reason to silently fall back to another skin.

## Where a theme decision belongs

`lib/theme/neu_theme.dart` and `lib/theme/material_theme.dart` are the only
places that decide type, shape and colour, together with Material palette
roles in `material_color_scheme.dart`. `material_chat_styles.dart` is a part of
the Material theme library and owns its chat, picker and media presentation.
A page that calls `copyWith` on a
`titleTextStyle`, sets its own `shape`, or hard-codes a colour role is doing the
theme's job, and the result will drift from the other pages.

The Material theme configures typography, card, app bar, navigation bar, divider,
list tile, input, chip, segmented button, all four button families, FAB, switch,
progress, tab bar, dialog, bottom sheet, popup menu, snack bar and tooltip. If a
page needs something outside that list, add it there first.

### Shared component presentation

`AppComponentTheme`, mounted by both theme builders, supplies conversation-row
radius, padding, avatar sizes, layout policy and floating-toolbar button style.
`ChatListItem` consumes that contract rather than checking the skin; its two
presentation widgets retain their original inline-status / trailing-status
layouts. Drafts, unread overrides, membership actions and navigation remain in
the stateful host. `GroupedRows` reads card/hairline/spacing from `context.tokens`.
`MaterialToolbar` applies the optional theme-provided style and is transparent
to its child when no override is present. Geometry interpolates and discrete
layout policies switch at the compatibility palette's midpoint.

## Type

`_buildTextTheme` in `material_theme.dart` gives every slot a size **and** a
weight. M3's `titleLarge` is 22 pt at w400, which reads as body text when it
titles a page, so the page-title token is 24/w600
(`materialPageTitleSize` / `materialPageTitleWeight`).

- Page titles use `headlineSmall`. `buildFloatingAppBar` gets it from
  `appBarTheme.titleTextStyle`, so call sites pass a bare `Text`.
- Self-drawn title rows (`CascadeTitle` in the chat, space and hidden-rooms
  pages) use `headlineSmall` too.
- Material root pages use `MaterialRootHeader`: compact headers use a 56 dp
  toolbar, 28 dp bottom corners, a 28/w700 title, and a 68 dp search slot
  (`56 dp` `SearchBar` + `12 dp` bottom padding). Wide list panes use
  an 84 dp toolbar and a 28/w700 title. Subpage app bars use 24/w600.
- Chinese line heights are tightened to 1.35–1.5. M3's 1.5 leaves list rows
  loose.
- Numeric slots use `FontFeature.tabularFigures()`, so counters, durations and
  speeds do not jitter as they update.

## Surfaces

Layering comes from fill lightness, not from borders or elevation. In dark mode a
step only ever goes **lighter**: a darker fill inside a lighter surface reads as a
hole, not as a layer.

| | page | card |
|---|---|---|
| light | `surface` | `surfaceContainerLow` |
| dark | `surface` | `surfaceContainerLow` |

The default purple tonal palette follows the HTML prototype's explicit roles
in `material_color_scheme.dart`. Other seed colours and scheme variants remain
generated; system colours and the existing background presets remain selectable.
`_surfacesOf` maps roles directly, without adjusting the page to enforce an
artificial page/card contrast threshold. Background presets update neutral
surfaces without replacing accent roles.

Cards carry `elevation: 0`. Shadows belong to what actually floats: the dock,
dialogs, menus, sheets.

## Message bubble surfaces

`TimelineBubbleFrame` owns the text container and joined-corner geometry.
Outgoing and incoming fills use `tokens.surfaces.bubbleOutgoing` and
`bubbleIncoming`: Material maps them to `primaryContainer` and
`surfaceContainerHigh`, with outgoing text on `onPrimaryContainer`;
Neu maps them to accent and its dense `NeuColors.card`, not the base card token.
Neu keeps its existing gradient/shadow switches. Outer and tail corners consume
`tokens.radii.bubble` / `tag`: Material uses 20 dp outer and 4 dp joined corners;
Neu keeps 18 dp outer and 6 dp joined corners. The legacy helper exports
remain available from `message_group.dart` for compatibility.

Material centres the reading region and caps it at 720 dp, with its own
MediaQuery width for media sizing. Text bubbles use 75% of that width, capped
at 540 dp, with 14 × 10 dp padding and a 16/26 body line height. Neu retains
68% of the viewport capped at 520 dp.
The text-bubble key stays on the actual container; menu, gesture and send-flight
wrappers stay outside. Media bubbles share shape/shadow helpers without gaining
an extra text container or changing their own sizing and transparent surfaces.

## Lists

The shape depends on whether the rows are **categories** or a **stream**.

- **Categorised rows** (settings, forms): each category is one card, with the
  hairlines inside it. Categories are the unit the reader navigates by, so
  giving each one a boundary helps.
- **A stream of like items** (chats, contacts, search results): bare rows on the
  page with hairlines between them. Nothing is being grouped, so a card would
  impose a boundary the content does not have, and once the stream is long the
  block is just a slab.

Do not carry a shape from one to the other. A settings page groups because its
items categorise; a chat list is a stream even though it is also made of rows.

### Categorised rows

`GroupedRows` owns one filled `Material` with the theme's card outline around
the category. Hairlines paint on top of that same fill. Individual rows use a
stadium for hover, focus, press and selection, as do filter chips.
Material cards and grouped settings use
28 dp circular corners from `material_theme.dart`, independent of the
new-skeuomorphic radius scale. Action buttons use a full pill; Material FABs use
56 × 56 dp icon-only controls with 16 dp circular corners.

Neither of the other two shapes works here. A card wrapped around the run draws
two boundaries, the card edge plus the hairline. Spaced-out cards turn the group
into a stack of pills, and the space costs a row of vertical room for nothing.

Rows must be wrapped in `Material`, not a `DecoratedBox`: `ListTile` paints its
background and ink splashes on the nearest `Material` ancestor, so a coloured
`DecoratedBox` above it hides them and the framework asserts.

The new-skeuomorphic branch keeps its own raised surface around the run, because
there the block is the structure and the rows are its contents. `GroupedRows`
handles both branches so call sites do not have to.

### Streams

`ChatListDivider` draws the hairline. It is the single switch, so no call site
needs a branch.

`ChatListDivider` draws the hairline, aligned with the stream's text. Material
chat and contact rows use a 44 dp avatar, 12 dp of horizontal row padding and a
12 dp content gap, so their divider starts at 68 dp; compact chat rows use a
40 dp avatar and a 64 dp inset. Material chat rows use 14 dp vertical padding,
36 dp corners and `secondaryContainer` selection, producing a 72 dp default
row. Dense rows retain 8 dp padding. Contact rows keep their own dimensions.
New-skeuomorphic rows retain their original geometry and accent-soft selection.

Room-management members and join requests follow the same bare-stream rule,
with 44 dp avatars and 12 dp content gaps. Their lazy rows keep long rooms
scrollable; request reasons wrap above the approval and rejection buttons.
Space member previews use the same identity rows, including Matrix IDs.
Conversation detail panes and their modal view use those same bare member rows,
without truncating names or Matrix IDs.
Ignored-user sheets wrap the full ID and place the unignore action below it.
The Material space index uses compact two-line rows with a 44 dp rounded-square
avatar. The first line pairs the name with an optional unread badge. The second
shows the visible direct room count and space topic.
Inside a space, the room directory retains the prototype's card grid. Each card owns its
ink and press feedback, with a 44 dp avatar and the shared list title style.

Material conversation titles use 16 dp type with a medium weight, rising to
semibold for unread rooms. Previews stay on one line to preserve list density;
time and unread markers share a separate trailing column. Membership actions
sit below the complete row, so accepting or rejecting an invitation retains
enough width with enlarged text. Contact message actions use unfilled icon
buttons, leaving accent fills to primary and selected actions.

Settings `ListTile` titles follow a separate alignment contract:
`contentPadding.left + minLeadingWidth + horizontalTitleGap` is 16 + 24 + 8,
matching `NeuSpacing.rowTitleInset` (48 dp). Changing any of those three requires
checking the group's divider inset too.

### Tones

Neutral categories sit on `surfaceContainerLow`; selected rows use
`secondaryContainer`. The compact root header and profile card use
`primaryContainer` with `onPrimaryContainer`. Space avatar fallbacks use primary,
secondary, tertiary and high-surface container roles keyed by space ID. Streams stay on the page
surface without an enclosing card.

## Row semantics

`_SettingItem.selects` separates the two meanings a row can have:

- `chevron_right` — this row goes somewhere.
- `unfold_more` — this row picks a value here (for example, the startup page on mobile).

Drawing one arrow for both left the user unable to tell a page push from a
picker until after the tap.

## Search and primary actions

`AppSearchField` uses the native M3 `SearchBar` in Material and `NeuTextField` in
new-skeuomorphic pages. The search bar is a flat pill; its
fill, shape and type come from `searchBarTheme`. Chat search remains a read-only
entry that opens the search route, while contacts filter in place. Material
keeps search in the fixed root header, using `surface` inside the compact tonal
header and `surfaceContainerHigh` inside plain pane headers. Neu preserves
its scrolling search and replacement header button. On compact Material chat,
space, contact and settings lists the search row folds into a toolbar icon
while browsing and returns at the top. Editable filters stay visible while
focused or showing a query. Space details keep the space name, actions and
room, member and about tabs pinned as the introduction scrolls away.

Message search shares sender, inclusive local-calendar dates and Matrix message-type
filters across both skins. Filters work without keywords and apply before paging.
Room details expose the same history-backed search as “聊天资料”, grouped into
images, videos, audio, files and links; this is not a browser of downloaded cache
files. Images and videos use responsive, month-grouped thumbnail grids; files,
audio and links remain compact streams. Search results show the same lightweight
previews without creating video players while scrolling. Opening media reuses the
account-scoped cache, decryption and viewers; “在聊天中查看” is a separate action.
Image galleries are limited to the currently loaded, filtered results in that
room. Link cards open only explicit HTTP(S) URLs and do not fetch third-party
page metadata. Encrypted media without a thumbnail stays a clickable placeholder
instead of downloading its full original for a preview. Older history is loaded
progressively, retaining the existing progress and retry controls.
Shared media has its own “聊天资料” page with a title, search field, fixed
categories and a separate sender/date filter status. Keywords and sender/date
filters apply across categories; clearing filters leaves the category selected.
Categories are created on first visit and retain loaded pages and scroll position
while inactive, but stop their history work and media previews. Changing the query
or filters resets their result windows; changing accounts discards all retained
categories and restoration data. Shared media consumes loaded search pages first,
then backfills one history batch at a time, continuing near the list end or via
an explicit action. Completion and recoverable failures are distinguished from
an incomplete history with no matches.
Category queries read the SDK event cache chunk by chunk and filter candidates
before building previews, rather than hydrating every full-text index hit.
Media history backfills also feed the Tantivy index because they advance the
shared event-cache cursor, but track completion separately so they never skip
the legacy cached-index migration. Keyword searches without a category retain
the full-text index path and share the same event cache and history cursor.
Search dates refer to the original message's SDK-validated timestamp, not the
time of an edit or redaction. The index stores `original_timestamp_ms` as an
integer and applies sender/date filters before hydration, preserving millisecond
precision and the half-open date interval. Hydration still validates filters.
Index and result ordering both use original time followed by original event ID,
newest first. Events without a recoverable original time are excluded rather
than being assigned an edit time or Unix epoch.
The `matrix-sdk` patch covers automatic indexing and explicit backfill. New
indexes live under `search_index/original-time-v1/`; legacy indexes and their
keys remain untouched. The `.cache-backfilled-v2` marker triggers a fresh bounded
walk of cached events, independent of the remote-history cursor. An interrupted
walk can replay events after restart without treating the old marker as complete.

Opening a search hit in chat keeps its query, filters, scope and loaded results
in an account-bound navigation session. A floating toolbar above the composer
offers newer/older hits, the loaded position (with `+` while history is incomplete),
return to results and close. Returning restores the result list's scroll offset.
The toolbar uses the shared `GlassPanel` floating material. While search navigation
is visible, the latest-message control uses an icon-only slot on the same row;
the unread capsule, when present, stays above that row instead of squeezing it.
The toolbar's main row and icon-only latest-message control share a 48 dp height.
Loading progress overlays the toolbar's bottom edge without changing its layout.
Up navigates to older hits; down navigates to newer hits. The history-browsing
notice appears once per search entry, not on each result navigation.
The floating date reads the first visible message below the header, independent
of scroll direction and whether a day separator is currently built.
Search filter status uses a solid overlay surface in Material and a floating
glass panel in Neu.
Navigation reuses timeline context loading and the existing message highlight;
global searches may move between rooms without stacking chat routes. At the
loaded boundary it refreshes a result prefix and backfills bounded history pages,
never treating the loaded count as a final total. Failures stay actionable rather
than skipping hits. Closing or changing accounts invalidates pending navigation.

On mobile, new chat and add space are icon-only FABs owned by the app's outer
Scaffold, so both clear the floating dock and snack bars. Standalone chat and
space pages own their own FAB; embedded desktop lists keep the toolbar action.
Material FABs omit visible labels and keep tooltips for discovery and screen
readers, including the selected-chat count when restoring hidden chats.

The settings profile card uses `primaryContainer` / `onPrimaryContainer`,
18 dp padding, a 52 dp avatar and an 18 dp title. Section headings use
`onSurfaceVariant`; primary colour marks selected values and primary actions.
The theme row summarizes the current family and brightness. Its detail page
shows the two choices separately and applies them together. Wide Material
layouts show the page beside the settings list.

## Dividers

`DividerThemeData` uses `onSurface` at 14%, never `outlineVariant`. The outline
role reads about twice as heavy on the dark page as on the light one, and it
carries the seed's tint.

## Glass

`GlassPanel` and the fade blurs are for layers that float **over** scrolling
content: the toolbar, a floating search field, chat overlays, sheet cards. A
large static panel uses `NeuSurface`; glass on it would drown the depth the
theme is built on, and cost readability.

Material root headers, subpage app bars and the navigation rail use opaque
semantic surfaces. The compact dock retains its blurred floating platter. Neu retains its fade
blur headers and floating overlays; the blur settings still apply there and to
shared overlays that explicitly use glass.

## Navigation

Material uses four destinations: chats, spaces, contacts and settings.
Below 600 dp, the 62 dp lens dock sits in a capsule, inset 16 dp horizontally
and 12 dp plus the bottom safe area. Pressing lifts the platter and magnifies
the lens; sliding carries its spring and jelly deformation across destinations.
In the compact layout, page swipes drive the same continuous position. Wider
layouts use the side rail to switch destinations. The dock hides while a single-pane
chat or a secondary detail is open. The rail defaults to 80 dp from 600 dp and 256 dp from 1200 dp.
The toggle spends 320 ms changing width and fading between layouts. Dragging follows the
pointer directly. Double-clicking the divider restores the responsive default. The
device remembers the preferred width and limits it to fit the window.
The collapsed rail centers four icon buttons with hover and keyboard-focus
labels. The stadium indicator stretches briefly toward the next destination as
the page fades in place. The
expanded rail shows destination names inline. The chat list offers space shortcuts by name in its filter row.

From 840 dp the conversation list opens beside the chat at a default width of
320 dp. Its divider remembers the user's width separately from the navigation
rail. Double-clicking resets it to 320 dp. At 1600 dp, room details default to a
persistent 360 dp supporting pane. Below that, details overlay the chat as an
end panel or, below 840 dp, a bottom panel. A modal panel can be dismissed by
its close button, barrier, Escape or back. The modal takes focus from the
underlying list and chat; the persistent pane does not.

`MaterialAdaptiveShell` keeps the same `MobileTabView` tree at every width.
`MaterialConversationLayout` retains the list and selected chat using stable
keys and Offstage rather than replacing routes. The chat receives a MediaQuery
for its actual pane. Selection, list position, focus and drafts survive resizing;
account switches intentionally replace the page tree. Single-pane chats disable
page swipes so message gestures cannot accidentally change the destination.
Conversation tools such as room discovery, pinned messages and room management
open in the chat detail pane. Back first closes the current tool. Selecting a
room from the conversation list returns the pane to its timeline.
Neu keeps the existing 960 dp desktop breakpoint and draggable split widths.
The M3 shell reuses the existing lens dock and its motion rather than replacing
it with native bottom-navigation transitions.

Settings, spaces and contacts use `MaterialListDetail`: one retained list and
one nested route stack per destination. Below 840 dp a selected detail fills
the content pane; at 840 dp the list stays beside it (320 dp, or 360 dp from
1200 dp). Back closes only the active destination's detail. Switching tabs and
resizing keep forms and routes alive; switching accounts resets them.
The empty selection belongs only to the split pane. On narrower windows the
list remains underneath route transitions, so entering and leaving a detail
never exposes a desktop placeholder.
In split layouts, new rooms and secondary routes fade in place. In single-pane
layouts secondary detail routes use a short horizontal slide and fade, and iOS
retains its native transition and back gesture. Their transitions never
replace the underlying list with a plain background between pages.
Settings reading surfaces cap at 720 dp and the profile form at 560 dp.
`MaterialDetailCard` keeps section headings and rows on the same filled surface.
Space details expose rooms, members and management through three tabs, retaining
the existing add/edit/remove/leave actions. Contact details use a tonal profile
card with the actual Matrix ID and the existing conversation and copy actions;
the list and profile share the same duplicate-request and account-switch guards.

## Motion and toolbar controls

`MaterialPress` wraps the complete filled control, including its background.
Its spring follows the control's `WidgetStatesController`, so touch, keyboard,
scroll cancellation and disabling all use the same press lifecycle. A quick tap
still rises before settling. Growth is capped by both a percentage and a pixel
budget so wide cards stay restrained. The render transform changes paint only:
layout, hit testing and popup anchors stay at rest. Reduced motion disables it.

`NeuAction`, `NeuButton`, `NeuIconButton` and space cards use that feedback in
Material. Their new-skeuomorphic branches keep their existing press treatment.
`NeuDecoration` interpolates raised and pressed depth through a flat surface:
outer shadows contract and fade before inner shadows grow. Buttons retain their
110 ms press transition, including smooth reversal when released partway through.
Toolbar icon controls use `MaterialToolbar` and a neutral filled pill, with the
style defined in `material_theme.dart`; inline buttons keep their usual fill.
Settings section headings use `titleSmall` rather than letter-spaced captions.

The available-update dialog groups the version, platform and package size in a
tonal summary card, followed by the release-note excerpt and full-notes link.
The Material dialog scrolls when its content exceeds the available height.

Material routes use Flutter's forward fade and horizontal slide on Android and
desktop; iOS keeps its native back gesture. `NeuColors` is also used as the
compatibility palette by shared widgets, so it interpolates every colour during
a theme transition instead of switching the whole palette halfway through.

## Desktop and tablet composers

Inline autocomplete floats above the composer without changing its measured
height or the timeline viewport. The popup follows the composer bounds and
caps its height at the available space above it. `@` and `#` retain their
identity completions; `:keyword` combines emoji, named text emoticons and
available Matrix image-pack stickers. Text candidates insert at the active
token. Sticker candidates explicitly say selection sends them, use the shared
sticker send path, and remove only the active token, preserving other draft text.

Material uses one floating `surfaceContainerHigh` capsule at every pane width:
28 dp corners, a 56 dp default height and a 720 dp maximum surface width, with
16 dp side and 12 dp bottom margins. Its editor has no nested filled field.
Neu retains its compact input and the wide editor with a top divider.
The wide editor centers short text vertically within its minimum height and
grows with multiline content up to its existing height limit.
Material has one plus button for attachments and chat tools. On desktops and in keyboard/mouse
mode it opens a menu with images first. On mobile touch it opens the picker.
Composer control shapes live in `material_theme.dart`: Material uses circular
icon controls and pill-shaped send buttons, while Neu retains its compact
rectangular controls. Thumbnail corners follow each skin's preview shape.
The device-local interaction
setting offers automatic, touch and keyboard/mouse modes. Automatic uses
keyboard/mouse on Linux, Windows and macOS, and touch on Android and iOS.
Keyboard/mouse targets are 32 dp; touch targets remain 48 dp. The mode also
controls plain-message drag selection, not hardware keyboard shortcuts or
secondary-click actions, which remain available in every mode.

Pane widths control layout; changing interaction mode never forces a wide
layout. The 600 dp expanded-editor threshold applies to Neu; Material keeps
its compact capsule at all widths.
Attachment and more controls sit before the editor; emoji sits after it, next
to send. Material capsule controls share a 48 dp bottom row with centered icons,
including the smaller keyboard/mouse targets.
Tablets follow system rotation, while phones retain the portrait preference.

Material interaction/startup choices use grouped radio rows with a
`secondaryContainer` selected fill. Attachment modes use the Material 3
navigation indicator and filled send actions on tonal surfaces, not Neu
shadows. Composer dialogs and menus inherit their theme's overlay shapes.

Staged images use a `surfaceContainerLow` card above the composer, with 18 dp
corners, a count, a clear action and 56 dp thumbnails. Sending disables both
clearing and individual removal. Neu retains its existing thumbnail strip.
On mobile, the emoji and sticker picker uses the classic left-aligned tabs,
compact emoji grid and outlined sticker thumbnails in both themes. Desktop
platforms use a composer-anchored popup with emoji/sticker tabs at the top,
continuous sections and a bottom category/pack strip that follows scrolling.
The desktop popup does not reserve timeline space; outside clicks and Escape
close it. Its tab indicator sits on the tab bar's bottom edge. Both desktop
footer strips start at the left and share 44 dp group buttons, 4 dp gaps and
6 dp outer insets. Group-button radius is the popup radius minus that inset,
keeping the bottom corner arcs concentric. Desktop search sits immediately
below the tabs, above the content. It filters the available Matrix image packs
by display name/scoped ID and image shortcode/body, rather than querying a
nonexistent global sticker directory. Emoji and sticker cells show delayed,
non-interactive hover cards with enlarged previews and name metadata.
Hover-card chrome follows the active skin: Material uses a higher semantic
surface, subtle outline and downward shadow; Neu uses a soft convex gradient,
top-left highlight and bottom-right shadow. Name and metadata have separate
foreground roles. Hover previews require 500 ms of pointer stability within
4 dp. Scrolling (including inertial/programmatic scrolling), pointer presses,
search changes and tab switches dismiss previews and pending timers. After
scrolling ends, a 250 ms cooldown and fresh physical mouse movement are required;
layout-driven mouse-enter events never arm previews. The overlay belongs to the
cell lifecycle and ignores pointer input. The active pack uses an
accent outline, and long-press previews use the floating rounded panel.
Video viewer counters use `labelMedium`; speed and menu controls share the
viewer pills, and volume uses the viewer's high-contrast slider colours.

Material code blocks retain the selected syntax theme, opacity and line numbers
inside a 12 dp frame; the language toolbar and copy action use Material surface,
text and button roles. Rich-message image placeholders use semantic surface and
icon colours in both brightnesses. Pending room-avatar previews match the circular
Material avatar, while Neu retains its rounded rectangle.

Notification message-mode selectors sit below their descriptions in Material.
Autocomplete identities allow two lines for each name and ID, with a row extent
derived from the active text scaler; keyboard scrolling uses that same extent.
The sent-message notice measures its themed label, retains a 48 dp minimum target
and clips its ink to the capsule. Send-flight start corners share the Material
composer's 28 dp radius; Neu retains its original motion geometry.

## Checking a change

Render the touched screen in both brightnesses at a phone width before and after.
A throwaway widget test does it: pump the page inside a `RepaintBoundary`, load
Roboto with `FontLoader` so text has glyphs, and write
`RenderRepaintBoundary.toImage` to a PNG outside the repository. Look for a card
that matches the surface it sits on, which means the page and card tones
collapsed, and for incorrectly paired text/container colour roles.

Test-environment caveat: the bundled test fonts have no CJK coverage, so Chinese
labels render as boxes. Read structure and tone from those shots, not labels.
