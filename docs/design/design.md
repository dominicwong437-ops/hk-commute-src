# HK Commute — Signage Design Tokens (`design.md`)

> **Source of truth**: [`lib/theme/app_tokens.dart`](../../lib/theme/app_tokens.dart) & [`lib/theme/app_theme.dart`](../../lib/theme/app_theme.dart)

## 1. Palette Tokens (Light & Dark)

| Token | Light | Dark | Contrast / Usage |
| :--- | :--- | :--- | :--- |
| `canvas` | `#F2F1EC` | `#0F1113` | Warm off-white / deep matte scaffold |
| `surface` | `#FFFFFF` | `#181B1F` | Cards, sheets, headers (0 elevation, 1px border) |
| `ink` | `#16181B` | `#F0EEE8` | Primary text (15.7–17.8:1 light, 14.9–16.3:1 dark) |
| `muted` | `#5C5A55` | `#A9A79F` | Secondary labels & captions (6.1–6.9:1 light, 7.2–7.9:1 dark) |
| `subtle` | `#8A8780` | `#8C8A82` | Non-text icons/hints in light; ≥ 5.0:1 in dark |
| `border` | `#DAD8D0` | `#2C3036` | 1px card & input borders |
| `borderStrong` | `#C9C7C0` | `#3F454E` | Outlined buttons & active dividers |
| `divider` | `#ECEAE3` | `#24282E` | List row separators |
| `segmentBg` | `#ECEAE3` | `#22262C` | Segmented control & subtle fill |
| `brand` | `#0F5257` | `#3FA3A9` | Primary CTA & active tab (`onBrand`: `#FFFFFF` / `#0A1F21`) |
| `positive` | `#0F7B4F` | `#4ADE80` | Live ETA & discounts (`positiveBg`: `#E6F3EC` / `#112A1E`) |
| `warnInk` | `#6B3D00` | `#FCD34D` | Service/transfer warnings (`warnBg`: `#FFF1D6` / `#2E210A`) |
| `danger` | `#A3141C` | `#F87171` | Errors & last-train alerts |
| `navBg` | `#16181B` | `#16181B` | High-contrast navigation accent |

## 2. Operator & MTR Line Tokens

| Operator | Fill | On-Color | MTR Line | Fill | On-Color |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `kmb` | `#D7111B` | `#FFFFFF` | `ISL` / `TWL` | `#007DC5` / `#E2231A` | `#FFFFFF` / `#FFFFFF` |
| `ctb` | `#F5C400` | `#16181B` | `EAL` / `KTL` | `#5EB7E8` / `#00AB4E` | `#0B2A3B` / `#16181B` |
| `nlb` | `#2C8C7E` | `#16181B` | `TKL` / `TCL` | `#7D499D` / `#F7943E` | `#FFFFFF` / `#16181B` |
| `gmb` | `#00744A` | `#FFFFFF` | `AEL` / `DRL` | `#00888A` / `#F173AC` | `#FFFFFF` / `#16181B` |
| `lwb` | `#F26B21` | `#16181B` | `SIL` / `TML` | `#BAC429` / `#923011` | `#16181B` / `#FFFFFF` |
| `tram` | `#007549` | `#FFFFFF` | `LRT` | `#D3A809` | `#16181B` |
| `ferry` | `#1D3F72` | `#FFFFFF` | `mtrBrand` | `#AC2E44` | `#FFFFFF` |
| `walkDash` | `#BDBAB1` | — | | | |

## 3. Typography & Component Rules
- **Font**: System Traditional Chinese font (no bundled custom/network font); `FontFeature.tabularFigures()` enabled across `TextTheme` styles.
- **Floor**: Body text `>= 13px` (`bodySmall: 13`), labels `>= 12px` (`labelSmall: 12`).
- **Shapes & Touch Targets**: Cards `radius 12`, `1px` border, `elevation 0`; `FilledButton` height `52`, `radius 12`; `SegmentedButton` `radius 10`; `Chip` `radius 18`; touch targets `>= 44×44dp`. No gradients or glassmorphism.
