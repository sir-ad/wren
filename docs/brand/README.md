# Wren brand kit

Everything here is drawn by [`scripts/brand/render.swift`](../../scripts/brand/render.swift) from the app's own design
tokens, so it stays in step with the product. Regenerate it all, plus the app icon, with:

```bash
swift scripts/brand/render.swift
```

The assets are under the project's [MIT License](../../LICENSE). Use them to write about Wren, link to it, or build on
it. Please don't use them in a way that suggests a fork or another product *is* Wren.

## The idea

Wren lives in the notch. The mark is what you actually see on your Mac: the black island at the top of the screen, and
Wren's orb glowing beneath it. The orb is ion blue while Wren listens and thinks; in the app it changes colour with state.

## Assets

| Asset | File | Use it for |
|---|---|---|
| <img src="wren-app-icon.png" width="96" alt="Wren app icon"> | [`wren-app-icon.png`](wren-app-icon.png) (1024²) · [`AppIcon.icns`](../../app/macapp/AppIcon.icns) | The app, store-style listings, avatars |
| <img src="wren-mark.png" width="96" alt="Wren mark: notch and orb"> | [`wren-mark.png`](wren-mark.png) (512², transparent) | Small spaces, favicons, social avatars |
| <img src="wren-lockup-dark.png" width="160" alt="Wren lockup on black"> | [`wren-lockup-dark.png`](wren-lockup-dark.png) · [`transparent`](wren-lockup-on-dark-transparent.png) | Headers on dark backgrounds |
| <img src="wren-lockup-light.png" width="160" alt="Wren lockup on white"> | [`wren-lockup-light.png`](wren-lockup-light.png) · [`transparent`](wren-lockup-on-light-transparent.png) | Headers on light backgrounds |
| <img src="wren-banner.png" width="160" alt="Wren banner"> | [`wren-banner.png`](wren-banner.png) (1280×640) | README hero, blog posts, slides |
| <img src="wren-social-preview.png" width="160" alt="Wren social preview"> | [`wren-social-preview.png`](wren-social-preview.png) (1280×640) | GitHub → Settings → Social preview, link cards |

## Colour

![The Wren palette: ion, mint, amber, coral, violet and ink](wren-palette.png)

Colour means state, never decoration. One accent at a time.

| Name | Hex | Means |
|---|---|---|
| Ion | `#6BD6FF` | Wren, listening for you or thinking. The brand colour. |
| Mint | `#73E69E` | Done, all good |
| Amber | `#FFBD4D` | Needs you |
| Coral | `#FF6B5C` | Listening (recording), or an error |
| Violet | `#B394FF` | Memory |
| Ink | `#000000` | Every surface: the notch is black, so Wren is too |

## Type

SF Pro Rounded (the system's rounded design) everywhere: semibold for the name and titles, regular for lines. The
in-app wordmark is `WREN` in bold with wide tracking; in prose, write "Wren", never all caps.

## Voice

Calm, precise, a little dry, never servile. Lead with the answer. Say what will happen before anything leaves the Mac.
The full guide is in [DESIGN.md](../../DESIGN.md) → Voice & content.

## Don'ts

- Don't recolour the orb outside the palette, or put it on a busy photo.
- Don't stretch, rotate or outline the mark.
- Don't call it "Jarvis". "Hey Jarvis" is only the default wake phrase, from a pretrained model.
- Don't imply Wren is made or endorsed by Anthropic.
