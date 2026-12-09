# Multi-currency by country (plan)

Status (10 Dec 2026): built, not yet committed / deployed.
- `SQLScripts/2624_currency_master.sql`: 198 countries, one currency each (code, name, symbol, symbol position, decimals,
  unit names for words), company / branch CountryId, company CurrencyId, `vw_CompanyCurrency`, `CurrencyCode` (default)
  on 11 bill / payment headers. No triggers (EF Core cannot save to tables with triggers). No Currency Master page.
- `EMR.Common.EmrCurrency`: company currency (cached 10 min), Format / Number / N / Wrap / InWords / PdfFormat,
  ApplyToMessage (WhatsApp / e-mail), per-request number format. `window.emrCurrency`, `emrMoney`, `emrMoneyText` in
  _Layout.
- About 1,150 hard-coded `₹` and the money `en-IN` formats replaced; about 640 amounts follow the currency's decimals and
  symbol position; 12 amount-in-words copies use one converter (Lakh / Crore for INR, Million for others).
- Company Create / Edit: Country and Currency dropdowns. Country Master list shows each country's currency.
- Messages: `{Currency}` placeholder; "Rs." / "₹" before an amount becomes the company symbol when not INR.
- PDFs: symbols the PDF fonts lack (Arabic script, ৳) print as the code ("AED 1,234.50").
- Branch-wise currency (option 2, 10 Dec 2026): `Branchmaster.CurrencyId` (empty = the company's), `vw_BranchCurrency`,
  Currency dropdown on the Branch screen; amounts follow the working branch; insert triggers on the 11 bill / payment
  tables record each new bill's branch currency (cancellations / refunds: the original bill's). EF Core is told about
  the triggers (PaymentHeader, DoctorDisbursal) so it does not use OUTPUT.
- Not done: cross-branch ("all branches") reports and dashboards still add amounts of different currencies together -
  they need a per-currency split (or exchange rates);
  quantities / percentages and `toFixed(2)` used in calculations stay 2 decimals; billing rounding in the
  procedures stays 2 decimals; branch screen keeps its country picker (CountryId is filled by the script).

## 1. What exists today

| Item | State |
|---|---|
| `dbo.CountryMaster` | Exists: CountryId, CountryCode (`IN`), CountryName, **Currency** (`INR`, free text), IsActive. 1 row (India). Screen: Countries (`CountriesController`). |
| `dbo.StateMaster` | Has CountryId. |
| `PatientMaster`, `Users` | Have CountryId. |
| `CompanyMaster.Country`, `Branchmaster.Country`, `CompanySettings.Country` | **Text** ("India" / "INDIA"), not a CountryId. |
| Rupee hard-coded | `₹` about 1,150 times in about 320 files (55 C# files, the rest views / scripts); `en-IN` number format in about 96 views / scripts; "Rupees / Paise" amount-in-words in 17 files; "Rs." in WhatsApp templates. |
| `ExpenseRequestLine.CurrencyCode` | The only currency column on a transaction (travel expenses). |

## 2. Database (one script, next free number, e.g. 2624_currency_master.sql)

**New `dbo.CurrencyMaster`**

| Column | Example | Note |
|---|---|---|
| CurrencyId INT PK | 1 | |
| CountryId INT FK → CountryMaster | 1 | a country can have more than one; one is its default |
| CurrencyCode CHAR(3) | INR | ISO 4217, unique |
| CurrencyName | Indian Rupee | |
| Symbol | ₹ | |
| SymbolPosition | Before / After | "₹ 100" vs "100 ₫" |
| DecimalPlaces TINYINT | 2 | JPY 0, KWD 3 |
| CultureCode | en-IN | number grouping (12,34,567.00 vs 1,234,567.00) |
| MajorUnitName / MinorUnitName | Rupees / Paise | amount in words on bills |
| IsDefaultForCountry BIT | 1 | one per country (filtered unique index) |
| IsActive, Created/Modified By/Date | | |

**Seed**: INR for India; a starter list (USD, AED, SAR, BDT, NPR, LKR, GBP, EUR, ...) with their countries, inactive
until a client needs them. `CountryMaster.Currency` (text) is copied into the master, then kept only for old code.

**Company and branch**
- `CompanyMaster`: add `CountryId` (FK) and `CurrencyId` (FK). Fill `CountryId` from the text `Country` ("India" → 1)
  and `CurrencyId` from the country's default currency.
- `Branchmaster`: add `CountryId`; currency always the company's (one currency per company). A branch abroad would be
  a separate company.
- Rule: when a company's country is chosen, its currency defaults to that country's default currency (can be changed
  to another active currency of that country).

**Transactions (history)**: add `CurrencyCode CHAR(3) NULL` to the bill / payment headers (LabOrder, OPD bill,
PaymentHeader, pharmacy sale, IPD bill, refunds), set from the company at save. Old rows stay NULL = the company's
currency. This keeps old bills right if a company's currency is ever changed.

## 3. Screens
- No separate Currency Master page: currencies are seeded by script for every country.
- **Country Master**: shows its currencies and the default one (the free-text Currency field becomes read-only).
- **Company Master / Profile**: Country dropdown (CountryId) and Currency dropdown filtered to that country, defaulting
  to the country's default currency. Branch: Country dropdown.

## 4. Showing amounts (the big part)
1. `ICurrencyContext` (EMR.Web and EMR.Api): the signed-in company's currency (code, symbol, position, decimals, culture,
   unit names), cached per company.
2. Helpers: `@Html.Money(x)` / `CurrencyFormatter.Format(x)` in C#; `window.emrCurrency = {code, symbol, decimals,
   culture, position}` in `_Layout`, and `EmrMoney.format(x)` in a shared script.
3. Amount in words: one `AmountInWords(x, currency)` using the major / minor unit names (replaces the 17 copies).
4. Replace hard-coded `₹`, `Rs.`, `en-IN` module by module: Billing (LAB, OPD, IPD, Pharmacy) → Payments / Refunds →
   Reports and registers → Dashboards → Print / PDF / e-mail / WhatsApp templates (`{Currency}` placeholder).
5. A grep check (like the query-string standard) so new code uses the helpers, not `₹`.

## 5. Order and effort

| Phase | Work | Effort |
|---|---|---|
| 1 | Script: CurrencyMaster + seed, Company / Branch CountryId + CurrencyId, back-fill | 1 day |
| 2 | Currency Master page, Country / Company / Branch screens | 2 days |
| 3 | ICurrencyContext, Money helpers, `window.emrCurrency`, amount in words | 1-2 days |
| 4 | Replace ₹ / Rs. / en-IN: billing and payments | 3-4 days |
| 5 | Reports, dashboards, prints, PDFs, templates | 4-5 days |
| 6 | CurrencyCode on transaction headers | 1 day |
| | Testing with a non-INR company (e.g. AED, 2 decimals, symbol after; and a 0-decimal currency) | 2 days |

About 3 weeks. Phases 1-3 give the masters and the default currency by country without changing any screen's look;
India stays exactly as today throughout.

## 6. Points to decide
- One currency per company (recommended) or per branch?
- Taxes (GST) are India-specific; another country needs its own tax setup - separate piece of work.
- Exchange rates / foreign-currency payments: not in scope (needs a rate table and two amounts per payment).
- Rounding: per currency decimals (0 / 2 / 3) - bills and payments must round the same way.
