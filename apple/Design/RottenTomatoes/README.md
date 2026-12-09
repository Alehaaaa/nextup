# Rotten Tomatoes score icons

The SVGs here are Rotten Tomatoes' own score icons, unaltered: the Tomatometer (fresh, rotten,
Certified Fresh) and Popcornmeter (hot, stale, Verified Hot) icons as rottentomatoes.com serves them
inline (`<svg type="positive">`, `type="certified-text"`, ...), taken from the copy NuvioMobile ships
(github.com/NuvioMedia/NuvioMobile, assets/ratings/icons). The app's asset catalog
(App/Resources/Assets.xcassets/Ratings/rating-rt-*.imageset) holds vector PDFs converted 1:1 from
these files with CairoSVG, because asset-catalog SVG support skips masks and CSS that they use.
Each `<mask>` in them is a single solid white shape, so the conversion swaps it for a `<clipPath>` with
the same shape (the same picture): iOS clipped the PDF soft masks too tightly at icon size, cutting
the tomato's right edge and the splat's bottom.

How they are used (rottentomatoes.com/about and /help_desk/licensing):

- Tomatometer: Fresh tomato at 60% or more, Rotten splat at 59% or less.
- Certified Fresh: only when Rotten Tomatoes has designated the title Certified Fresh (75%+ steady,
  5+ Top Critics, 80+ reviews wide / 40+ limited or streaming, TV seasons 20+). Nextup takes the
  designation from MDBList's `certified-fresh` keyword and never infers it from the score.
- Popcornmeter: full bucket (Hot) at 60% or more, tipped bucket (Stale) at 59% or less.
- Verified Hot: only when designated (Verified Audience Score 90%+, 500+ verified ratings wide /
  250+ limited); from MDBList's `certified-hot` keyword.
- The icon sits to the left of the score and is never altered.
