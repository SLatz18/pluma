# Pluma design system

Pluma's user-facing language is a native macOS automation:

**WHEN** a trigger happens → **THEN** pluma acts → **RESULT** describes what
the writer can accept, dismiss, insert, or test.

## Source of truth

All semantic tokens and reusable components live in `Pluma/DesignSystem`.

- `PlumaTheme` owns color, typography, spacing, radius, control, motion, and
  AppKit overlay values.
- `FeatureDefinition` owns feature names, symbols, tints, flow copy, and status
  vocabulary.
- `Components.swift` owns cards, pages, automation steps, setting rows,
  notices, badges, insets, empty states, and shared-setting links.
- `OverlayPresentation` is the semantic input to the single pure-AppKit
  floating-pill renderer.

Use semantic macOS colors and SF Symbols. Outside the documented platform-native
exceptions below, do not introduce a raw feature color, corner radius, type
size, locally constructed card, badge, or pill in a user-facing view.

## Page composition

Feature pages use `DSFeaturePage`, which supplies the shared header and
WHEN → THEN → RESULT flow. Put feature-specific controls below it.

Both layouts use one window and `MainNavigation`. In Compact, the gear,
⌘, and the menu bar's Settings… open Settings directly in the same frame.
Keep the five tool tabs visible and the gear highlighted. Done, Escape and
the active gear return to the last tool. Keep the header fixed while the
content scrolls. AI & models, Writing & style, Keyboard, Privacy & permissions
and Developer expand in place, one at a time. The gear opens with all five
collapsed. Classic retains its General, AI, Writing and Privacy sidebar pages.
Its layout flag lives under Developer mode in Compact.

Keep feature controls on the tool that uses them. Autocomplete and Dictation
link to one set of shared controls in Writing & style. Their popup and inline
choices are independent. The Overview header links to AI & models and its
permissions row opens Privacy & permissions. Use the same engine pickers on
each tool and in AI & models. Label the cloud choice with the selected service,
and disable it while a custom address is invalid.

The AI page is the one control center for every engine, model, voice, data-path
badge, and shared OpenAI credential. It binds directly to each owning feature
controller: never copy a selector into page-local state and never add a global
provider or model that erases feature-specific choices. Feature pages may show
the same selector when it helps the workflow, but it must use the identical
binding. Enablement, shortcuts, recipes, Reader rate, and playgrounds remain on
their feature pages. Other settings pages hold only cross-feature concerns (app
behavior, Caps Lock, writing context and style, privacy). A feature's
display name comes from `FeatureDefinition.name` and is the same string in the
menu bar, the page hero toggle, and the Overview card — surfaces may add
detail (a shortcut hint) but never rename the feature.

AI → feature links use a contextual target and return route. They must land on
the exact section they name, focus the relevant control when possible, and
offer a predictable return to the originating AI section.

Use:

- `DSCard` or `.dsCard()` for a raised surface.
- `DSInset` for editors and readouts inside a card.
- `DSSettingRow` or `DSToggleRow` for preferences.
- `DSStatusIndicator` for neutral, ready, attention, recording, or failure.
- `DSNoticeRow` for a permission or error plus an optional action.
- `DSEmptyState` when a collection has no content.

Platform-native `List`, `Form`, `Picker`, `TextEditor`, alerts, and standard
buttons are valid exceptions when they are not restyled into a new visual
component. The hidden Developer page is intentionally utilitarian and exempt.

Non-activating overlays that must remain outside SwiftUI's display cycle are a
documented AppKit exception. The autocomplete pill, the notch HUD, and the
rewrite-feedback HUD may use `NSPanel`, `NSVisualEffectView`,
`NSGlassEffectView`, and native AppKit controls because hosting
these transient surfaces in SwiftUI previously caused display-cycle constraint
re-entry crashes. These overlays must still use semantic system colors and
native controls, remain non-activating, and preserve keyboard and accessibility
behavior. Renderer-specific AppKit geometry and type metrics may remain local
when they are not reusable by SwiftUI surfaces. Keep each exception explicitly
allowlisted in `scripts/check-design-system.sh` so new AppKit visual primitives
still fail CI.

### Where status lives

Use `OverlayPresentation.status(...)` for progress, listening, permission
requests and failure notices. `SuggestionOverlayController` defaults to
Bottom center. Status notices in Settings (General in Classic) also offers
At the notch and Near the caret. Keep Autocomplete's Popup and Inline
choices on its own page, independent of the Settings navigation.

## Review

Check each changed surface in light and dark appearance, increased contrast,
reduced motion, keyboard navigation, and the minimum supported window size.
SwiftUI reveal animations must use `DS.Motion.reveal(reduceMotion:)` with the
view's `@Environment(\.accessibilityReduceMotion)` value; AppKit overlays
consult `DS.Motion.reduceMotion` so both go instant when the user turns
motion effects off.
Add a preview or Developer-gallery state when a shared component gains a new
normal, selected, disabled, loading, permission, error, or destructive state.
The `PlumaUITests` target covers real-window navigation and keyboard paths; it
is intentionally separate from the headless unit-test scheme because macOS UI
testing requires an unlocked interactive login session.
