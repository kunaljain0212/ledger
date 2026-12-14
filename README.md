# Ledger

A manual money-management app for iOS & Android — track bank/cash/investment
accounts, credit cards, transactions, tags, recurring rules and statistics.
Flutter + Firebase.

## Quick start

```bash
flutter pub get
flutter run          # runs on in-memory fixtures until Firebase is configured
flutter test         # unit + widget tests
flutter analyze
```

## Layout

```
lib/
  core/        theme tokens, Money type + formatter, Firebase bootstrap
  domain/      enums + immutable models (Account, SubAccount, Transaction, Tag …)
  data/        LedgerRepository interface, in-memory adapter, Riverpod providers, fixtures
  widgets/     design-system components (MoneyText, cards, chips, rows)
  features/    screens (app_lock, home, accounts, transactions, statistics, shell)
  routing/     go_router config
design/        Ledger.dc.html — the source design reference
docs/          ROADMAP.md (screen inventory + phases), FIREBASE_SETUP.md
```

## Key design principles carried into code
- **Colour is never load-bearing** — every amount has a sign glyph + a screen-reader label.
- **Money is integer minor units**; INR uses lakh/crore grouping (`₹8,09,500`).
- **Net worth = assets − card outstanding**; available credit is never counted.
- **Transfers & balance corrections** are excluded from income/spending analytics.

See `docs/ROADMAP.md` for status and the phased plan, and
`docs/FIREBASE_SETUP.md` to enable cloud sync.

## MCP connections

The Firebase backend includes an authenticated remote MCP server for account/tag
and friend discovery, transaction search and creation/editing/deletion, shared
expense creation, automatic unsettled-statement reconciliation, and Insights.
See [MCP setup](docs/MCP_SETUP.md) for deployment, OAuth, supported operations,
and connection instructions for Claude and other MCP clients.
