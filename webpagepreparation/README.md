# Web page preparation

The text for the Playground Tracker website, one file per page. Since
2026-11-25 these are published with GitHub Pages (https://anelcelik.github.io/playground/) by
`.github/workflows/pages.yml` on every push that changes this folder. Jekyll
turns the Markdown into pages; `_config.yml` keeps README.md,
app-store-connect.md and the screenshots off the site.

## Pages Apple needs

| Page | File | Needed for | Required? |
| --- | --- | --- | --- |
| Privacy policy | privacy-policy.md | App Store Connect "Privacy Policy URL" | Yes, for every app |
| Support | support.md | App Store Connect "Support URL" | Yes |
| Home | index.md | App Store Connect "Marketing URL" | No, optional |

app-store-connect.md is not a web page: it holds the texts to paste into App
Store Connect when the app is submitted (subtitle, description, keywords,
review notes and so on).

## Filled in (2026-11-25)

- Support e-mail: info@celikovic.xyz
- App Store link: https://apps.apple.com/app/id6839346089 (works once the app is live)
- Price: US$0.99, paid once
- Copyright name: Anel Celikovic

Don't put double curly braces in these files: Jekyll would treat them as
template code and print nothing.

## Keep the privacy policy in sync

privacy-policy.md is the same text the app shows under Settings > Privacy
(IOS/lib/screens/privacy_screen.dart). When one changes, change the other,
and update its "Effective" date.
