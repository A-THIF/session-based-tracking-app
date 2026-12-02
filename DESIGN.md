# Trace — Screen Design Reference

## Overview

Trace is a privacy-first real-time peer tracking app. There is no account system — identity is a self-claimed username stored locally. Sessions are ephemeral: a 6-character code connects two people, they track each other on a live map, and the session is destroyed when the host ends it.

The UI is built around a dark, technical aesthetic: deep navy backgrounds (`#0F172A`), brand teal (`#4ECDC4`), muted blue-grey text, and a neon glow visual language carried through the map, polyline, and spotlight screens.

---

## Navigation Flow

```
IdentityScreen  ──(first launch)──▶  HomeScreen
                                         │
                        ┌────────────────┴────────────────┐
                        ▼                                 ▼
               startNewSession()                  joinSession(code)
                        │                                 │
                        └──────────────┬──────────────────┘
                                       ▼
                               WaitingRoomScreen
                                       │
                          ┌────────────┴────────────┐
                          │  host taps START or      │
                          │  session_state:started   │
                          ▼                          ▼
                    TrackingScreen  ◀──── (rejoin from HomeScreen)
                          │
                          ├── SpotlightScreen  (push, full-screen overlay)
                          │
                          └── HomeScreen  (via End/Leave + popUntil)
```

`RouteSignScreen` is an archived auth entry point (email / anonymous paths) that is not wired into the current navigation stack.

---

## Screens

### IdentityScreen
`lib/src/views/identity/identity_screen.dart`

**Purpose:** First-launch onboarding. User picks a display name — no email, no password.

**Layout:**
- `TRACE` wordmark centered at top
- Tagline: *"No account. No number. Just your identity."*
- Labelled text field: `PICK YOUR NAME` with a dice icon (`casino_outlined`) that calls the backend for random name suggestions
- `CLAIM IDENTITY` full-width teal-bordered button at the bottom, shows inline `CircularProgressIndicator` while claiming

**State:** Local `_isClaiming` bool prevents double-taps. On success, `Navigator.pushReplacementNamed('/home')`.

**Colors:** `#0F172A` background · `#4ECDC4` teal accents · `#7A9BC0` secondary text · `#1E293B` input fill

---

### HomeScreen
`lib/src/views/home_screen.dart`

**Purpose:** Session entry point. User either creates a new session or joins an existing one.

**Layout (top to bottom):**
1. Radar icon in a rounded square with blue glow, `TRACE` wordmark, subtitle
2. `RejoinBanner` — conditional, shown only when a saved session code is found in SharedPreferences after a crash
3. `ActionCard` — "Start a Session" teal card
4. `JoinCard` — text field + join button for entering a 6-character code
5. Footer hint text

**Interactions:**
- Both actions gate through `PermissionGuard.checkSettings` before proceeding
- `ref.listen` on `sessionProvider` navigates to `WaitingRoomScreen` when status → `waiting`
- Error states surface as a red-accented `SnackBar`
- Loading state disables both cards and shows an inline spinner

**Background:** `#0F172A`

---

### WaitingRoomScreen
`lib/src/views/waiting_room_screen.dart`

**Purpose:** Lobby. Both users land here after joining. Host waits for peer to appear before starting.

**Layout (top to bottom):**
1. Top bar: `WAITING ROOM` label + red `CANCEL` pill button (async, awaits `cancelSession`)
2. `SessionCodeCard` — displays the 6-character code in large blue text with a share hint
3. `RadarAnimationWidget` — 180px animated scanning pulse
4. Presence section:
   - Host sees `HostMemberSection` (list of connected members)
   - Guest sees `GuestStatusSection` (waiting state)
5. `StartTrackingButton` — host-only, disabled and dim until `hasPeer == true`

**Guards:**
- `_hasNavigated` bool prevents the `pushReplacement` to `TrackingScreen` from firing more than once if the listener triggers multiple times
- `terminated` status shows a non-dismissible `AlertDialog`: "The host has ended this tracking session." → pops dialog, awaits `cancelSession`, then `popUntil(isFirst)`

**Background:** `#0F172A`

---

### TrackingScreen
`lib/src/views/tracking_screen.dart`

**Purpose:** Core live tracking view. Full-screen map with floating UI layers.

**Stack layers (bottom → top, render order):**

| Layer | Widget | Notes |
|---|---|---|
| 1 | `MapViewWidget` | CartoDB Dark Matter tiles, animated markers, neon polyline |
| 2 | `ProximityInfoWidget` | Floating bottom card: distance, ETA, speed legend, spotlight toggle |
| 3 | `Positioned.fill` → `AnimatedOpacity` | Route loading overlay: black87 + teal spinner + "Calculating route..." — fades out when `routePoints` arrives. `IgnorePointer` stops it consuming touches after fade |
| 4 | `RecenterFab` | Top-right, `top: 52`. Crosshair (overview) ↔ compass (guided) mode toggle |
| 5 | `EndSessionButton` / `LeaveSessionButton` | Top-left, `top: 52`. Role-gated: host sees red END, guest sees amber LEAVE |
| 6 | Waiting UI | `Positioned.fill`, `Colors.black45` scrim + centered card: *"Waiting for [peer] signal..."* — shown when `peerPos == null` |
| 7 | `SpotlightScreen` | `Positioned.fill`, only when `isPeerSpotlighting == true` |

**Listeners (in `build`):**
- `sessionProvider` → `terminated`: shows inline `AlertDialog`, pops dialog, awaits `cancelSession`, invalidates `liveTrackingProvider`, pops to root
- `sessionProvider` → `presentMembers` shrinks (host only): SnackBar *"A guest has left the session."*
- `liveTrackingProvider` → `showBatteryWarning`: one-shot SnackBar *"Low battery: Location updates slowed..."*, then calls `clearBatteryWarning()`

**Back button:** Double-tap pattern via `_lastBackPress`. Second tap within 2s calls `cancelSession`.

**Camera:** `_fitCamera` fires on every frame via `addPostFrameCallback`. Only runs when `cameraMode == overview` and both positions are available. Fits bounds of both positions + all `routePoints` with padding `top:80, bottom:150, left:40, right:40`.

**Background:** `#0F172A`

---

### SpotlightScreen
`lib/src/views/spotlight_screen.dart`

**Purpose:** Immersive full-screen color signal — user holds up their phone so their peer can visually locate them in a crowd.

**Modes:**
- `isSelf = true`: User is broadcasting. Shows instruction text + their username prominently. Bottom button is a circular X (dismiss).
- `isSelf = false`: Peer is broadcasting. Shows *"[Name] is spotlighting. Look for the teal screen."* Bottom button is a pill "✓ Found you!" on white.

**Background:** `SpotlightRadialGlow` — a full-screen `RadialGradient` that breathes between `TraceColors.neonTeal` (center) and `TraceColors.deepTeal` (edges) on a 2500ms reversing loop.

**System UI:** `initState` calls `SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky)` — hides status bar and nav bar entirely. `dispose` restores `SystemUiMode.edgeToEdge`.

**Typography:** All text via `TraceTypography`. Instruction text at `bodyLarge`, username at `headlineMedium` (34px bold, letter-spacing 0.8).

---

### RouteSignScreen *(archived)*
`lib/src/views/auth/route_sign_screen.dart`

An early auth screen with two options: *Start Anonymously* and *Sign In With Email*. Routes to `/auth/anonymous` and `/auth/email` which are not implemented. Not connected to the current navigation stack — kept as a design reference.

---

## Design System

All screens use values from `lib/src/theme/`:

| Token | Value | Usage |
|---|---|---|
| `TraceColors.background` | `#121212` | Default scaffold background |
| `TraceColors.surface` | `#1F1F1F` | Cards, dialogs |
| `TraceColors.neonTeal` | `#00D1B2` | Primary accent, buttons, polyline core |
| `TraceColors.deepTeal` | `#0A2E2A` | Spotlight gradient edge |
| `TraceColors.secondary` | `#FFC857` | Secondary accents |
| `TraceColors.accent` | `#FF5D73` | Destructive / error |
| `TraceColors.textPrimary` | `#F5F5F5` | Body text |
| `TraceColors.textMuted` | `#BDBDBD` | Secondary labels |

`TraceTypography` provides `headlineMedium`, `titleLarge`, `bodyLarge`, `bodyMedium` — all wired into the global `ThemeData` via `buildRetroTheme()`.

**Rule:** No inline hex color values in widgets. All colors reference `TraceColors` or `Theme.of(context)`.

---

## Dialog Patterns

All session lifecycle dialogs follow the same pattern:
1. Show dialog with `barrierDismissible: false`
2. On confirm CTA: `Navigator.pop(ctx)` first to dismiss the dialog
3. Await the async provider call (`cancelSession` / `leaveSession`)
4. Call `ref.invalidate(liveTrackingProvider)` to sweep stale GPS cache
5. `Navigator.of(context).popUntil((route) => route.isFirst)` to return home

Dialogs are defined in `lib/src/widgets/dialogs/session_alerts.dart`:
- `showConfirmEndDialog` — host kills the room
- `showConfirmLeaveDialog` — guest quietly exits
- `showHostEndedDialog` — guest notified of remote termination
