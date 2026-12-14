# QuantumBilling business guide

This document explains the business records, user journeys, calculations, integrations, and operating limits present in this repository. It describes application behavior; the tax rates, thresholds, due dates, and portal payloads implemented in code are not a verification of current statutory requirements.

For installation and demo login, start with [Getting started](getting-started.md). See [Database](database.md) for tables and relationships, [Technical architecture](technical-architecture.md) for implementation, and [Configuration](configuration.md) for environment variables and integration setup.

## 1. Purpose and scope

QuantumBilling is a web application for maintaining customers, preparing GST-oriented invoices, presenting invoice documents, requesting e-invoice registration, recording goods movement, receiving invoice payments, and reviewing billing information.

The main operational sequence is:

```mermaid
flowchart LR
  A[Configure business] --> B[Maintain clients]
  B --> C[Prepare invoice]
  C --> D[Review document and tax totals]
  D --> E[Email or share invoice]
  D --> F[Request e-invoice registration]
  D --> G[Generate e-way bill]
  E --> H[Customer views invoice and pays]
  H --> I[Reconcile payment]
  I --> J[Review dashboard and reports]
  C --> J
```

The repository contains billing and receivable functions. It does not contain a general ledger, a purchase accounting system, inventory balances, payroll, or bank statement reconciliation. A client can be categorized as a supplier, but that classification does not create a purchase ledger.

## 2. Business, account, and customer boundaries

| Term | Meaning in this application |
| --- | --- |
| Installation | One deployed application and PostgreSQL database. Accounts and installation-level records are shared here. |
| Business / organization | A firm with its own company details, GSTIN, invoice numbering, clients, documents, and settings. The business context creates a separate PostgreSQL schema such as `biz_1`. |
| User account | A person who signs in. Profile details, authentication tokens, and two-factor enrollment belong to the account. |
| Membership | The connection between a user and a business, with an `owner` or `staff` role. The same user can hold different roles in different businesses. |
| Client | A customer or other counterparty maintained in the business's client directory. A client record is separate from an application login. |
| Public invoice recipient | Someone opening a tokenized invoice link. They do not need an application account to view the document or start payment. |

The application supports creating businesses, choosing the current business, business memberships, and separate business tables. Authenticated workspace routes require a valid business choice, and database queries and business event topics follow that choice. Public invoice links and payment callback URLs resolve a business by slug; older unscoped links resolve business 1. Background jobs run in the business that queued them, and the daily scheduled tasks visit each active business in turn. [Technical architecture](technical-architecture.md#multi-business-model) describes how each entry point selects its business.

Within a business, staff collaborate on the same books. Client and invoice access is not restricted to the person who created the record.

### Choose or create a business

The business menu and `/businesses` list the active businesses the signed-in user belongs to. If the account belongs to exactly one business, it is selected automatically. With several memberships and no valid previous selection, workspace routes redirect to the picker.

The picker is a full-screen step without the app sidebar. Each card shows the business's logo, or an illustration when it has none, and the person selects a card and presses Continue. Choosing a business posts to `/businesses/:id/switch`, verifies membership, saves the choice in the browser session, and shows a short confirmation screen (`/businesses/ready`) before opening the dashboard. Other workspace tabs using the same sign-in session are told to reload into the selected business. Different browser sessions can work in different businesses.

Someone who owns at least one active business can open `/businesses/new`, supply a name and optional GSTIN, and create another firm. Creation builds its schema/tables, organization settings, default invoice design, and creator's owner membership before switching the browser into it. A staff-only account cannot open the business creation page. An account with no active memberships sees the picker empty state and needs an owner to add it.

## 3. People, roles, and sign-in

The access model has two roles:

| Role | Business responsibility | Access implemented around the role |
| --- | --- | --- |
| Owner | Administer the business and its team. | Team administration and the full backup download are protected at the router. SMTP, integrations, and security sections check owner access. |
| Staff | Carry out billing and operational work. | Authenticated invoice, client, e-way bill, recurring, report, compliance, and Bin routes. There is no separate read-only or accountant role. |

Team administration at `/settings/team` works on the selected business. Owners can invite/add members, change roles, remove a membership, and revoke pending invitations. The application refuses to demote or remove the last owner. Removing someone from one business leaves their account and their memberships in other businesses intact.

Owners can also create an account directly from the same page, as owner or staff, alongside invitations rather than instead of them. The owner sets a username, email, and temporary password and hands that password over in person. The account joins only the selected business, starts confirmed, and can sign in straight away, but until its holder replaces the temporary password with a different one at `/users/set-password`, no other page or business opens. An email that already has an account is refused, with a pointer to Invite instead, so this never changes an existing account. Creating an account needs a recent sign-in, is limited to 20 an hour per owner, is recorded in the audit log, and is emailed to the business's owners. A pending invitation for the same email in this business is withdrawn; invitations elsewhere are untouched.

Registration accepts the first account on an empty installation; subsequent self-registration requires an invitation. Invitations bind an email address to a business and a role, expire, and are claimed once. The context can add an existing account to an invited business, or let a new account accept pending invitations for its email.

Authentication features include password sign-in, email confirmation, emailed sign-in links, forgotten-password reset, password and email changes, optional remembered sessions, and TOTP two-factor authentication with recovery codes. The first account on a new installation starts unconfirmed; its confirmation email completes activation. An account created from an invitation is confirmed at sign-up, because the invitation link already proved the address, and can sign in straight away. Demo account provisioning is described separately in [Getting started](getting-started.md), without publishing a shared password in this guide.

Cancel on the two-factor setup screen discards a pending enrolment. To turn off active two-factor authentication, use **Turn off** after a recent sign-in. That action sends a security alert email.

### First sign-in

Each account sees a short onboarding flow at `/onboarding` once, on its next sign-in: a welcome screen, the person's name, job title, phone and bio (prefilled from the account), the organisation's name, contact email, phone, GSTIN and state (owners only; staff see their business read-only), and a closing screen. Any step can be skipped; finishing or skipping records the account as onboarded and the flow does not return.

## 4. Configure the firm before invoicing

Settings are divided into independently saved sections. A change in one section is validated against that section's fields. Only business owners can change the bank or UPI details shown to customers. Payee changes notify the owners and appear in the audit log with account numbers masked. Each invoice keeps the bank and UPI details it was issued with, so a change applies to new invoices only: the PDF, public page and UPI QR of an invoice already issued keep the old details. A quotation, which is not paid, shows the current details.

| Section | Business information maintained |
| --- | --- |
| Company profile | Choose **Add logo** or **Change logo** to upload a company image. It saves automatically. The profile also shows names, GSTIN/PAN/state, address and contacts, financial year, currency and team size, with links to edit them. `/settings` opens here. |
| General | Company/trade name, address, city, PIN, phone, contact email, GSTIN, PAN, state, currency, financial year, time zone, and date format. |
| Invoice | Number prefix, next number, number padding, default due days, default terms, and the bank details (account name, bank, account number, IFSC, branch) printed by a design's Payment details block. |
| E-Way Bill | Default transport mode, transporter identifier, value threshold, and an auto-generate preference. Hidden for a VAT business. |
| Tax | The tax regime (India GST or VAT). Under GST: the default line GST rate and flags for cess, composition scheme, and TDS. Under VAT: VAT number and country, whether prices include VAT, whole-unit rounding, and the VAT rates table. Staff can read this section; only owners change the regime and rates. |
| Customization | Company logo and invoice design templates. |
| Notifications | Invoice-created, e-way-bill-generated, and filing-reminder preferences, plus the reminder lead window. |
| SMTP | Mail host, port, credentials, SSL setting, sender address/name, test delivery, and recent delivery results. |
| Integrations | Calendar connections (Google Calendar, CalDAV, private feed), UPI details, Razorpay keys, IRP-related settings, and an outbound webhook URL/secret. |
| Security | Allowed IP addresses/CIDRs, idle session timeout, mandatory two-factor preference, one device at a time, and audit retention. |
| Preferences | Language and list page-size preferences. These settings should not be read as a promise that every screen is translated or consumes every preference. |
| Backup & Restore | JSON business data export and restore. |
| Data model | Owners only, at `/settings/data-model`: the business's own fields on clients, invoices, invoice lines, credit notes, e-way bills, and recurring profiles. See [Custom fields](#custom-fields). |

New invoice and recurring profile dates, dashboard and report periods, compliance dates, and the Bin's relative deletion labels follow the business time zone. In India the next calendar day starts at midnight IST; in the UK and the EU it starts at local midnight in both winter and summer time.

The time zone list has India, the Gulf VAT countries, the UK and each EU country (with the Canary Islands and the Azores). Switching the tax system to VAT, or changing the VAT country, moves the business to that country's zone unless its zone was changed by hand. Recurring invoices are issued at 07:00, filing reminders arrive at 08:00 and calendars sync at 08:30, all in the business's time zone.

Some preferences are stored ahead of complete operational support. In particular, invoice totals currently keep cess at zero; saving cess/TDS flags does not introduce cess/TDS line calculations. The e-way-bill auto-generate preference does not replace the explicit generation workflow described below.

SMTP passwords, Razorpay secrets, IRP passwords, and webhook secrets saved through Settings use encrypted database fields. Secret inputs are write-only: saved values are not sent back to the browser, and submitting a blank secret preserves the stored value. Environment-supplied credentials and deployment encryption keys are described in [Configuration](configuration.md).

IP allowlists, idle timeout, mandatory two-factor enforcement, and one device at a time read installation-level security settings because they must apply before choosing a business. They protect the shared sign-in, rather than changing independently as a person switches firms. The Security form loads these shared rules and saves them transactionally with the business's security settings. An owner changing these rules affects everyone on the installation. Audit retention remains a business setting.

**One device at a time** (off by default) lets an account be signed in on only one device. When someone signs in on a second device while the first is in use, the second device is not let in: it waits, with only a Sign out button. The first device gets a prompt on whatever page it has open, naming the browser and IP address. *Sign out here* signs the first device out and lets the second in; *Continue* keeps the first device and refuses the second. The check runs only after the password and any two-factor code are accepted. A device counts as in use only while it is inside the idle timeout, so an abandoned device never blocks anyone; an unanswered request closes after two minutes; and resetting the password signs out every device, which is the way back in if the first device is lost. Turning the rule on signs nobody out; it applies from each person's next sign-in.

### Tax regime: India GST or VAT

Each business charges either **India GST** (the default, and the behaviour described throughout this guide) or **VAT**, for businesses in the UAE and other Gulf states, the UK, and the EU. An owner picks the regime in Settings → Tax.

Choosing VAT asks for the business's VAT country and VAT number (a UAE TRN is 15 digits, a Saudi VAT number is 15 digits that start and end with 3, a UK number is `GB` and 9 or 12 digits, an EU number starts with its country code). The first save adds that country's usual rates, for example Standard 5%, Zero-rated, Exempt, and Reverse charge for the UAE, or 20%, 5%, zero-rated and exempt for the UK. For European Union member states, starter rates are managed in a dedicated data module (`QuantumBilling.Tax.EURates`) with verified provenance traceable to the European Commission Taxes in Europe Database (TEDB), covering standard, reduced, and super-reduced rates across all member states along with shared EU zero-rated, exempt, and intra-EU reverse charge rules. After that the owner adds, edits, archives, restores, and picks the default rate in the rates table. A rate has a name, a category (standard, reduced, zero-rated, exempt, reverse charge, or out of scope), a percentage with up to two decimals, and an optional note. Zero-rated, exempt, reverse-charge and out-of-scope rates always charge 0%. Every change to a rate, including the presets added on the first save, is written to the audit trail.

Two VAT settings change the arithmetic:

- **Prices include VAT.** Typed rates are taken as VAT-inclusive, and the VAT is backed out of them.
- **Round to whole units.** The grand total rounds to a whole dirham or pound, with the difference in round-off. It is off by default under VAT and on by default under GST.

Every invoice keeps the regime, rounding, and inclusive-pricing settings it was raised under. Switching regime later does not change or recalculate any existing invoice, and credit notes follow the regime of their invoice.

Under VAT, the India GST features are hidden from the menus and refused if reached directly: IRP e-invoice registration and the e-invoice XML, e-way bills and their settings, the GSTR-1 export, the HSN finder, and the GST filing calendar. The compliance page stays, with the business's own tasks. A GST business sees no change.

The business currency (Settings → General) can be INR, AED, SAR, QAR, KWD, BHD, OMR, GBP, EUR, or USD. New invoices and quotations take that currency, and amounts and the amount in words print in it, for example "Dirhams … and Fils … Only". INR uses Indian digit grouping (1,50,000); the others use Western grouping (150,000).

KWD, BHD and OMR have three decimals (1 dinar or rial = 1000 fils or baisa), so their amounts print as 12.345 and their forms accept three decimal places. They need the VAT tax regime: a GST business can't pick them, and the regime can't be switched to GST while the business bills in one. A saved invoice or quotation keeps its currency. Once the business has clients, documents or a default amount on a money custom field, its currency can only change to one with the same number of decimals, because client balances, credit limits, money custom fields and their defaults are stored in the business currency and would otherwise be misread by a factor of ten.

#### Saudi Arabia: ZATCA Phase 1

A business on VAT with Saudi Arabia as its VAT country, billing in SAR, issues invoices that follow ZATCA's Phase 1 ("generation") rules. The invoice renderer prints the following for invoices, including invoices with the Credit Note or Debit Note document type, on the PDF, the print page, the public page and the invoice page:

- **The title in English and Arabic.** An invoice whose client has a VAT number is a standard tax invoice, "Tax Invoice / فاتورة ضريبية". One whose client has none is a simplified tax invoice, "Simplified Tax Invoice / فاتورة ضريبية مبسطة". Notes read "Credit Note / إشعار دائن" and "Debit Note / إشعار مدين", with "Simplified" when the client has no VAT number.
- **A QR code**, after the totals, holding the five Phase 1 fields as Base64 of a TLV: the seller's name, the seller's VAT number, the time of issue, the total with VAT, and the VAT. ZATCA's VAT app and any QR reader can read it.
- **Arabic beside the English.** The seller's Arabic name and address print under the English ones, and the design's default labels (Bill To, Invoice Date, Qty, Grand Total and so on) print with their Arabic. A standard invoice also prints the client's address and VAT number, and the VAT amount and total with VAT on each line.

Settings → General then shows **Company Name (Arabic)** and **Address (Arabic)**. The Arabic name is also the seller name in the QR code; left blank, the English name is used. It can be at most 255 bytes, about 127 Arabic letters, because each QR field has a one-byte length. The same form asks for a five-digit Saudi postal code in place of the Indian PIN, and the time zone moves to Asia/Riyadh.

Each invoice keeps the Arabic name, address and VAT country it was raised with, so changing Settings later does not change an issued invoice's QR code or Arabic text. The QR time of issue is the invoice date at the time of day the invoice was created, as the clock read in Riyadh, and is the same on every copy. The time is in the QR code only; the document prints the date. Saudi invoices in a currency other than SAR, and quotations, print without the QR code.

### Custom fields

An owner can add the business's own fields, such as a PO number, a project, or a delivery slot, at Settings → Data model. Each tab is one record type: Clients, Invoices, Invoice lines, Credit notes, E-way bills, and Recurring profiles.

A field has a label, a type, optional help text, and a "required" switch. The types are text, long text, number, money, date, yes/no, single choice, multiple choice, email, phone, and web address. Choice fields keep a list of up to 100 options, each with a colour. Every type except multiple choice can have a default, which new records start with. Up to 50 active fields are allowed per record type. Switches on each field decide where it appears:

| Switch | Effect |
| --- | --- |
| Column in the list | A column on the Clients or Invoices list. Client and invoice fields only. |
| Filter | A filter on the Clients or Invoices list. Single choice, multiple choice and yes/no fields only. |
| Printable on invoices | An invoice field becomes available to the invoice designer's Custom fields block; an invoice-line field prints as an extra item-table column whenever a line has a value. Invoice and invoice-line fields only. |
| Included in the API | Read and written through the API on clients and invoices. On by default. |

Staff fill the fields in on the client, invoice, credit note, e-way bill and recurring-profile forms; line fields appear on each invoice line. Client and invoice pages show the values in a Details card, and the sales register CSV and e-way bill CSV add one column per field. A recurring profile's values carry over to each generated invoice when the invoice has a field with the same key and type.

Fields can be reordered at any time. A field's type can be changed freely until some record holds a value; after that only text ↔ long text and single → multiple choice are allowed. Renaming a choice keeps the values that use it. Archiving a field hides it everywhere but keeps its values, so issued invoices still show them, and it can be restored. A field can be deleted only when no record holds a value for it. Every change to a field is written to the audit trail.

## 5. Client directory

Create a client at `/clients/new`, edit it from its detail page, and use `/clients` to search, filter, sort, and page through the directory.

Search matches a client's name, GSTIN, email, tax number, or phone. A phone can be typed the way it was written down, with spaces, dashes, brackets, a leading 0, or its country code (`+91 98765 43210`, `09876543210`); a number starting with `+` matches only clients with that country code.

A client stores:

- Registration type: Registered Business, Composition Scheme, SEZ Unit, Unregistered, Overseas, or Consumer.
- Name, display/legal name, GSTIN, PAN, business type, and Customer/Supplier/Both category.
- Email, phone, and phone country code.
- Billing and shipping addresses, including state and PIN; shipping can copy billing.
- Credit limit, payment terms in days, opening balance, notes, and Active/Inactive/Blocked status.

Registered, composition, and SEZ client types require a GSTIN. The application checks GSTIN/PAN formats, agreement between a PAN and the PAN embedded in a GSTIN, and the GSTIN state prefix against the chosen billing state. It does not contact a government service to verify registration status or calculate a GSTIN checksum.

For a VAT business the client form asks for the client's country and VAT number instead, and checks the number's format for that country; the GSTIN, PAN and state checks are skipped. The form also shows any custom fields defined for clients.

The directory's outstanding figures are, per client, the invoices still owed plus non-cancelled debit notes, less non-cancelled credit notes, floored at zero. A credit note on a paid invoice counts too, so it reduces what the same client owes on other invoices. Credit limits, opening balances, and client status are stored client attributes; they are not a full credit-control or account-ledger engine. A saved credit limit does not establish an enforced approval workflow for new invoices.

Changing a client later does not automatically rewrite the customer details copied onto an existing invoice.

When importing clients, payment terms must be 0 to 365 whole days. The importer accepts a day count, phrases such as `Net 30`, `Net30`, `Net-30` or `30 days`, and `Due on receipt` for zero days. Rows with invalid terms appear under **Needs fixing** in the preview.

## 6. Prepare and issue an invoice

### Document inputs

The invoice editor at `/invoices/new` accepts the client, document date, due date/payment terms, place of supply, invoice type, line items, remarks, terms, and design. Invoice types offered by the model are Tax Invoice, Bill of Supply, Export Invoice, Credit Note, and Debit Note. Offering a document type does not imply that every downstream integration accepts it.

Each item contains a description, optional HSN/SAC code, quantity, unit, rate, GST percentage, and display order. Supported units are Nos, Kg, Ltr, Mtr, Box, Set, Pcs, and Hrs. Quantities must be positive and can have up to three decimal places. A rate can have as many decimal places as the invoice currency (two, or three for KWD, BHD and OMR) and must be non-negative. In the invoice and quotation editors, enter `0` for a free line. A blank rate must be filled before saving. The line GST choices currently come from the compiled list `0`, `5`, `18`, and `40`.

**HSN/SAC suggestions (GST only).** As a line's description is typed, a small list under its HSN/SAC box suggests codes, best first, at most five. The business's own past lines come first (codes and rates it has already used on GST invoices and quotations not in the Bin, for descriptions sharing a whole word, singular or plural, most used first, marked "Used before"); then the built-in HSN finder list (marked "HSN finder"). Typing digits in the HSN/SAC box lists the finder's codes under that prefix instead. Each suggestion shows the code, HSN or SAC, its GST rate and a short description.

Picking one fills that line's HSN/SAC and GST rate, and nothing else. A rate the form no longer offers (an old slab on a past invoice) is not copied; only the code is. If the line already has a code or a GST rate that didn't come from a suggestion (typed by hand, saved on the document or copied from a quotation), picking asks first. A new line still on the default 18% is filled without asking. A picked line shows a "Suggested" tag until its code or rate is edited, and a note ("Suggested HSN 9401 at 18% — please verify against your product classification.") for a few seconds, announced to screen readers. When nothing matches, the line stays empty, and "Find HSN/SAC" opens a search of the finder by item or code in place, with a link to the full HSN finder. Arrow keys in the line's description or HSN/SAC box, or in the search, move through the list, Enter picks, and Escape closes it. Enter in the search box moves to the first result; it never saves the document. Suggestions are off for a VAT business and VAT documents. The finder's list covers common items only; a code it does not have must be looked up and typed.

At least one item, the invoice date, the place of supply, and the client name are required. A due date cannot precede the invoice date. Payment term presets include Due on Receipt and Net 7/15/30/45/60 Days, with a Custom option.

On a VAT invoice each line picks one of the business's active VAT rates instead of a GST percentage, and a new line starts on the default rate. There is no place of supply. Under either regime a Reverse charge switch marks the whole invoice as reverse-charged (see [Reverse charge under GST](#reverse-charge-under-gst)). HSN/SAC stays optional. The line keeps a copy of its rate's name, category and percentage, so editing or archiving the rate later does not change the invoice.

### Numbering and snapshots

Saving an invoice consumes the next configured number and advances the counter in the same database transaction. The settings row is locked during allocation, and an invoice-number unique constraint provides a second check. A Draft consumes a number too. Moving a document to the Bin or deleting it permanently does not give the number back.

GST (Rule 46(b) of the CGST Rules) limits a document number to 16 characters: letters, digits, `-` and `/`. Settings → Invoice checks each series' prefix, padding and next number against that limit and refuses to save a combination that would produce a longer number. A prefix must start with a letter or a digit from 1 to 9. The panel previews the next invoice, credit-note, debit-note and quotation numbers as you type.

A prefix can contain date tokens, filled in from the document's date: `{FY}` for the financial year (`25-26`), `{FYYY}` for its long form (`2025-26`), `{YY}` for the two-digit year and `{MM}` for the month. `INV/{FY}/` numbers invoices `INV/25-26/0001`, `INV/25-26/0002`…. A prefix can't start with `{MM}`, because a document dated January to September would then start with 0, which GST doesn't allow.

Only `{FY}` and `{FYYY}` start a new series. Each financial year then has its own counter, which begins at 1 with the first document dated in it, so an invoice backdated to 31 March takes the next number of the year that ended, not the new one. For such a prefix, Next number is the next number in the current financial year: changing it changes only this year's series. A document numbered in one financial year can't have its date moved to another. Every other prefix, `{YY}` and `{MM}` included, has a single series that never restarts, and the panel says so under the preview. Switching a prefix between the two kinds carries over the number the preview shows.

The new-invoice and new-quotation forms show the number the document will get from the date entered, and it is assigned when the document is saved.

The document stores copies of customer and issuing-company details alongside the client relationship. The company snapshot is populated at creation, so subsequent company setting changes do not automatically replace the issuer block on saved invoices.

The selected design's layout XML is also copied to the invoice. A Draft can refresh that layout snapshot when edited; a document beyond Draft keeps its saved layout. Template accent color and the organization logo are read live, so a historical document can still change its branding when those values change.

### Calculation rules

Money is held as integer minor units of the invoice currency (paise for INR, fils for AED and KWD, pence for GBP), while the forms accept whole units with up to the currency's decimals: two, or three for KWD, BHD and OMR. A GST invoice is calculated in these steps:

1. Calculate each line as quantity × rate and round half-up to the nearest paisa.
2. Compare company state with place of supply. When they match, work out each line's CGST and SGST separately at half its GST percentage, each rounded half-up to a paisa, so the two are always equal. Otherwise the line's tax is IGST at its full percentage, rounded half-up to a paisa.
3. Add line amounts to get taxable value, and add each tax head across the lines.
4. Keep cess at zero in the current implementation.
5. Round the payable total to the nearest whole rupee, half-up, and store the difference in `round_off`.

For example, 2.5 units at ₹99.99 produce ₹249.98 before tax. For a matching company state and place of supply, 9% of that is ₹22.4982, so CGST and SGST are ₹22.50 each. The pre-rounding amount is ₹294.98; `round_off` is ₹0.02 and the payable grand total is ₹295.00.

Because each half is rounded on its own, a line's tax within the state can differ by a paisa from the same line's IGST: ₹555.61 at 18% is ₹50.00 CGST + ₹50.00 SGST, but ₹100.01 IGST.

An issued invoice keeps the totals it was saved with. Saving it again works them out afresh only when a line changes, or something the tax depends on: the tax regime, place of supply, company state, reverse charge, prices including tax, rounding to whole units, or currency. A Draft is worked out afresh on every save.

Invoices saved before each half was rounded on its own halved the total tax instead, so a head can differ from its lines by up to a paisa a line. The e-invoice and GSTR-1 put that difference on the last line, so the lines add up to what the invoice records. A bigger difference is not rounding: GSTR-1 reports each line as it works out, and the e-invoice export and IRN request refuse the invoice and say so.

### Reverse charge under GST

Some supplies are taxed on the recipient rather than the supplier: the services notified under section 9(3) of the CGST Act (and section 5(3) of the IGST Act), such as legal services from an advocate, goods transport by a GTA, or sponsorship. The supplier issues the invoice, but the recipient pays the GST to the government. (Section 9(4), purchases from an unregistered supplier, is the recipient's self-invoice and is not something this app issues.)

The Reverse charge switch on the invoice and quotation forms, and `reverse_charge` in the API, mark such a document. It follows the same design as a VAT reverse-charge invoice:

1. The GST is worked out per line as usual, then moved out of what is charged: CGST, SGST, IGST and cess are 0 on the invoice, and the grand total is the taxable value plus the round-off to the rupee.
2. The tax the recipient pays is kept in its own columns (`rc_cgst_amount`, `rc_sgst_amount`, `rc_igst_amount`, `rc_cess_amount`).
3. The client must have a GSTIN: the tax moves to a registered buyer.
4. The document, its PDF and the public page print the Rule 46(p) declaration "Tax payable on reverse charge basis: Yes" under the totals, with each head's rate and amount, for example "IGST @ 18% (payable by recipient) ₹18,000.00".
5. Payment links and the UPI QR use the balance after any credit or debit notes. The buyer pays no reverse-charge tax to the seller. Reports, the dashboard's tax figure and receivables count only the tax charged, so a reverse-charge invoice adds its taxable value and no output tax.
6. GSTR-1 reports the invoice in B2B with `rchrg` "Y", its taxable value, the recipient's tax per rate and its invoice value (the grand total). The e-invoice sends `RegRev` "Y", reports the tax in the item and value details, and leaves it out of the item and invoice values, which the IRP allows on a reverse-charge invoice.
7. A credit or debit note on such an invoice charges no tax either; it records its share of the recipient's tax (`rc_tax_amount`), worked out from its taxable value, and GSTR-1 reports that share with `rchrg` "Y".

Until this was added, the switch was VAT-only and the API refused `reverse_charge` for GST; a crafted form submit could still set it, and GSTR-1 then flagged a tax-charged invoice as reverse charge. The flag now means the same thing in the totals, the document and every export.

A VAT invoice is calculated differently:

1. Calculate each line as quantity × rate and round half-up to the smallest unit, as under GST.
2. Group the lines by VAT rate. Work out each group's VAT once, on the group's total, rounding half-up. Zero-rated, exempt, reverse-charge and out-of-scope groups carry no VAT but still get a row.
3. With "prices include VAT", a group's net is its total × 100 ÷ (100 + rate), and the VAT is the rest.
4. On a reverse-charge invoice every line is charged at 0%, and the document prints "Reverse charge: the customer is to account for the VAT."
5. Round the grand total to a whole unit only if the invoice's rounding setting is on.

For example, 2.5 units at AED 99.99 produce AED 249.98. At 5%, VAT is AED 12.50 and the total is AED 262.48, with no rounding by default. With VAT-inclusive pricing, a line of AED 105.00 at 5% is AED 100.00 net plus AED 5.00 VAT. The per-rate rows are saved with the invoice, and a document that mixes rates prints them as a VAT summary.

Totals are saved with the invoice rather than reconstructed whenever it is viewed. Changing calculation code later therefore does not silently recalculate every old document.

Exchange rate, export type, and LUT fields exist in the model too. Each invoice is billed and totalled in its own currency, and reports add amounts as stored. The conversions to rupees are a foreign-currency invoice's e-invoice (section 8) and an export's lines in the GSTR-1 export (section 12). These fields do not establish a complete foreign-exchange ledger or all export tax treatments.

### Status and document actions

Stored invoice statuses are Draft, Pending E-Invoice, E-Invoice Generated, E-Invoice Failed, Paid, Credited, and Cancelled. Credited is set by credit notes, not chosen; see [Credit and debit adjustments](#11-credit-and-debit-adjustments).

```mermaid
flowchart LR
  D[Draft] -->|Request registration| P[Pending E-Invoice]
  P -->|Worker succeeds| G[E-Invoice Generated]
  P -->|Validation or provider fails| F[E-Invoice Failed]
  F -->|Retry registration| P
  D -->|Verified payment| V[Paid]
  G -->|Verified payment| V
  D -->|Credit notes reach the total| C[Credited]
  G -->|Credit notes reach the total| C
  C -->|Debit note| D
```

This diagram shows the main implemented actions, not an enforced accounting state machine. Statuses are fields used by forms, jobs, filters, and integrations; the application does not provide a separate finalization or posting ledger. Review an issued document's changes and cancellations as operational decisions rather than assuming every status transition is blocked automatically.

The invoice detail page supports previewing the document, editing it, viewing/downloading PDF, sending it by email, opening a public client link, requesting an e-invoice, creating an e-way bill, generating a payment link, and raising a credit/debit adjustment.

### Quotations

A quotation (estimate) at `/quotations` uses the invoice form's client picker, lines, HSN/SAC and tax calculation. Quotations and invoices follow the same calculation rules for GST, VAT, place of supply, inclusive pricing and rounding. In place of payment terms it has a **Valid Until** date, which cannot fall before the quotation date. The new-quotation form fills it in from **Quotations Valid For (days)** in Settings → Invoice: 30 by default, from 1 to 365. The setting only sets the form's default; existing quotations keep their dates. Owners can add custom fields to quotations and quotation lines in Settings → Data model; they appear on the form, under Details on the quotation page, and in the API, as they do for invoices.

Quotations take their own consecutive series, `QT-0001`, `QT-0002`…, allocated like invoice numbers under the same settings-row lock. The prefix and next number are set in Settings → Invoice, sharing the invoice padding, the 16-character limit and the date tokens; a `{FY}` prefix starts a new series each financial year. Taking a quotation number never touches the invoice series.

```mermaid
flowchart LR
  D[Draft] -->|Mark as sent| S[Sent]
  D -->|Accepted| A[Accepted]
  S -->|Accepted| A
  D -->|Declined| X[Declined]
  S -->|Declined| X
  A -->|Convert to invoice| I[Invoice linked]
```

Statuses are stored as Draft, Sent, Accepted and Declined, and only these buttons change them; a form or API post cannot set a status. **Expired** is not stored. A Draft or Sent quotation shows as Expired once the business's local date passes Valid Until. An expired quotation can be declined but not sent or accepted; editing it to a later Valid Until brings it back. Only Draft and Sent quotations can be edited. Each status change is written to the audit log.

**Convert to Invoice** appears on an Accepted quotation that has no invoice yet. It opens the new-invoice form filled with the quotation's client, place of supply, currency, design, lines, remarks and terms, dated today and with the usual payment terms. The user can review and change it before saving. Saving uses the business's current tax settings. If the invoice amount or currency differs from what the client accepted, whether from edits to the form or from the current tax settings, the form shows both totals and asks for confirmation before saving. **Keep editing** closes the prompt without saving. A saved invoice takes the next invoice number and links to the quotation. The quotation then shows "Converted to INV-…", and the invoice shows "From quotation QT-…". A quotation converts only once: the save locks the quotation row and checks it again, and a unique index on `invoices.quotation_id` stops two saves at the same moment.

The quotation prints with the business's invoice design, titled "Quotation", with "Quotation Date" and "Valid Until" in place of the invoice dates. A quotation cannot be paid, so the print has no payment block (UPI QR or bank details), no payment terms, no status watermark and no invoice custom fields.

**Sending to the client.** Every quotation has a client link, `/q/:slug/:token`, shown under **Client link** on the quotation page with a copy button. A quotation saved before links existed gets one from **Make a client link**. **Email to client** sends the quotation, with its PDF attached and the link, to the client's email or another single address. Delivery is queued and retried like invoice email, and appears in the email ledger. Emailing a Draft marks it Sent. An expired quotation can't be emailed until its Valid Until is extended.

The client opens the link without an account. The page shows the quotation and offers **Accept quotation**, **Decline** and **Download PDF** (`/q/:slug/:token/pdf`) while it is Draft or Sent and not expired. The client's answer is applied by the same rules as the buttons in the app, is written to the audit log with no user, and notifies through webhooks. Once answered or expired, the page says so and shows no buttons. Treat the link like an invoice link: anyone who has it can read and answer the quotation. A quotation in the Bin, an unknown token, or an unknown business slug opens nothing.

Quotations are not supplies. They appear in no tax figure: not the dashboard, the reports, the GSTR-1 export, the e-way bill prompts or receivables. Only the invoice made from a quotation counts. Deleting a quotation moves it to the Bin, which stops its client link working; it can be restored from there, or deleted permanently by an owner, together with its lines. A converted quotation can't be deleted: it is kept with its invoice.

## 7. Customer delivery and payment

### PDF and email

Invoice preview and PDF output use the invoice document/layout system. PDF generation uses a headless Chromium browser; it requires the browser runtime described in [Getting started](getting-started.md). The customer-facing document can include company branding, customer details, lines, tax totals, terms, and available QR codes.

Invoice and payment-receipt emails are queued. A delivery ledger records queued, sent, and failed outcomes, and background jobs define retry behavior. SMTP can be configured through Settings or deployment configuration. In a standard local environment, the Swoosh development mailbox lets a developer inspect messages without actually sending them to customers. Account confirmation/reset mail is sent immediately through the current business when one is selected, otherwise business 1; its relay and delivery ledger follow that choice. Queued document mail is sent from the business that queued it, using that business's SMTP settings and delivery ledger.

### Public invoice page

A public token gives access to the invoice page at `/p/:slug/:token` and its PDF at `/p/:slug/:token/pdf`. The link resolves the business by slug independently of the recipient's sign-in state. Legacy `/pay/:token` and `/pay/:token/pdf` links resolve business 1. The recipient can read the invoice and start payment without creating an account. Treat a public link as access to that document: anyone who possesses the link can use it. The token has no implemented time-based expiry field. A binned invoice is excluded from public lookup, and unknown business slugs do not resolve another firm's invoice.

### Razorpay and direct UPI

Online payment is offered for INR invoices only. An invoice in another currency shows "Online payment not available for AED" (or its currency) instead of a Razorpay link or UPI QR code.

Razorpay payment links and direct UPI QR codes use the invoice total plus issued debit notes and less issued credit notes. Offline payment recording also requires the full balance after notes. The original document total continues to determine tax and reporting. If a note changes the amount on a Razorpay link already issued to an unpaid invoice, the application withdraws that link and cancels it in Razorpay. The customer's next Pay (or the business's "New link for the balance" button) creates a new link for the balance, under its own reference. A payment that still arrives on the old link is refused and raised with the owner for refund. If Razorpay will not cancel the old link, the owner is told to cancel it in the Razorpay dashboard. Credentials are read from the organization's saved settings first, then the environment. Development/test can allow simulated payment links; a simulated URL does not prove a payment can be collected. Production missing-key and request failures return an error instead of inventing a successful live link.

Direct UPI QR codes use the UPI VPA the invoice was issued with (see section 4), payee name, invoice reference, and amount. Without a configured VPA, a payment QR is not drawn. A scanned QR by itself does not mark the invoice paid; the application needs a verified provider webhook or an explicit reconciliation operation.

The Razorpay webhook checks a signature over the raw request body, applies source rate limits, deduplicates provider events, and checks invoice currency/amount before marking an invoice Paid. Payment-link events also check the link identifier where one was issued. The amount check accepts a payment from the invoice balance up to 5% over it, which covers a gateway fee the customer pays; anything outside that is rejected, audited and raised to the owner. It does not maintain a partial-payment balance or allocate an overpayment account. Configure a business callback at `/api/webhooks/razorpay/:slug`; the legacy `/api/webhooks/razorpay` path resolves business 1. This selects that business's webhook ledger and invoice numbering independently of browser sessions. Signature verification uses that business's own Razorpay webhook secret from Settings → Integrations, so one business cannot sign deliveries for another; business 1 alone falls back to the deployment's `RAZORPAY_WEBHOOK_SECRET` while it has none.

Successful reconciliation saves the payment reference, updates open screens, records an audit event, produces a notification, queues a receipt when a client email exists, and emits the configured `invoice.paid` webhook. Repeated reconciliation of an already Paid invoice does not send another receipt. Payments for binned invoices are still looked up so received money is not discarded merely because the document left the active list.

## 8. E-invoice registration and exports

E-invoice registration is part of India GST. A VAT business has no e-invoice actions, and an invoice raised under VAT is refused even if the business later switches back to GST. The API answers `409 gst_only`.

An invoice can be registered when its client has a GSTIN or it is an export. A domestic B2C supply needs no IRN, so its invoice has no Generate IRN action, and the API, the XML download and the worker refuse it; the API answers `409 einvoice_not_applicable`.

An export is decided as in GSTR-1 (section 12): export type `EXPORT_WITH_PAY` or `EXPORT_WITHOUT_PAY`, or the form's "Export Invoice", to a buyer with no GSTIN. A buyer with a GSTIN is in India, so its invoice stays B2B whatever its export type. An export's e-invoice has supply type EXPWP (IGST paid, refund claimed) or EXPWOP (under a LUT or bond), chosen as GSTR-1 chooses WPAY and WOPAY. Its buyer is unregistered (`URP`) and abroad (state code and place of supply 96, PIN 999999), so no Indian PIN is needed. Its export details say whether a refund is claimed and, for a foreign-currency invoice, name the currency. The country code is left out, because a GST business can't record a client's country yet.

The e-invoice is in rupees. A foreign-currency invoice is converted at its own exchange rate, with each figure's rounding put on its largest line so the lines add up, and the invoice's own total is given as the foreign-currency total. The round-off takes up whatever conversion leaves between the lines and that total. An export is refused, naming what to correct, when it charges CGST or SGST, or when it is marked as without payment but charges IGST. Any invoice in a foreign currency is refused when it has no exchange rate or the default rate of 1. The exchange rate can't be set in the invoice form yet.

Requesting an e-invoice queues an Oban job and immediately shows Pending E-Invoice. The worker is designed to validate the invoice and then request an IRN. Success stores the IRN, acknowledgement number/date, signed QR payload, and signed invoice data; failure records E-Invoice Failed and is eligible for worker retry. The job carries the invoice's business, so it reads that business's IRP credentials and updates the invoice in its own books.

The IRP client defaults to sandbox mode (`IRP_SANDBOX=true`) and also simulates a response when required environment credentials are absent. Simulated IRNs and signed payload strings are local test artifacts. Each invoice records which mode produced its IRN (`irn_mode`): a demo IRN is shown in an amber "Demo IRN – not registered with the IRP" panel instead of the verified one, its QR is captioned as not verifiable, and the GSTR-1 export leaves it out. The live client uses environment credentials; saving IRP-related settings alone does not fully configure that live path.

An IRN can be cancelled from the invoice page within 24 hours of its acknowledgement (Rule 48(4), CGST Rules), with one of the IRP's reasons (duplicate, data entry mistake, order cancelled, other) and remarks of up to 100 characters. The action is offered only while it can succeed: not after 24 hours, not while a live e-way bill uses the IRN, and not once the invoice is paid, credited or already cancelled; a credit or debit note against the invoice also blocks it. Each of these is checked again with the invoice locked. A live IRN is cancelled on the IRP under the GSTIN the invoice was issued with, and only when the server has live IRP credentials; a demo IRN is cancelled locally and nothing is sent. Cancelling the IRN cancels the invoice, cancels its payment link, records who did it in the audit log, and sends `invoice.irn_cancelled` then `invoice.cancelled`. If the IRP confirms but saving that fails, the server tries once more and otherwise logs an error and tells the user not to cancel again. After 24 hours, a credit note is the way to reverse the invoice.

The XML download is a separate operation. It exports invoice data using e-invoice vocabulary after validation; it does not issue an IRN, sign a QR code, or change the invoice status. Its validation can reject an invoice accepted by the ordinary editor, including unsupported document types, missing required seller, buyer, or item details, or line tax that does not add up to the invoice's CGST, SGST and IGST.

## 9. Goods movement and e-way bills

E-way bills are part of India GST. Under VAT the E-Way Bills page, its settings, its export, and the invoice's "Generate e-way bill" action are hidden and refused. Bills issued before a switch to VAT can still be printed.

An e-way bill belongs to an invoice. A bill records its number, issue date, validity end, status, distance, transport mode, vehicle or transport document, transporter details, cancellation information, Part-B vehicle history, and validity extensions.

The normal workflow is:

1. Select an existing eligible invoice or generate a bill from its detail page.
2. Supply transport and consignment details.
3. Request the bill number, save the returned/local test details, and review the document.
4. If the vehicle changes, record a Part-B update with the new vehicle (or, for Rail, Air and Ship, transport document), place, mode, and reason.
5. If the goods will not arrive before the bill expires, extend its validity (Rule 138(10)).
6. Cancel a bill through the cancellation action when required, with a reason.

**Transport modes.** Road needs a vehicle number in the `MH01AB1234` format. Rail, Air and Ship need the transport document instead: the railway receipt, airway bill or bill of lading number and date, sent to the portal as `transDocNo` and `transDocDate`. The vehicle number is optional for them. The same rule applies to a Part-B update and to an extension of moving goods.

**Validity, in Indian time.** Validity is one day per 200 km or part of one, ending at 23:59:59 IST on the last day; the day of generation is counted on the Indian date. IST is a fixed UTC+05:30. `valid_until` is stored in UTC and shown in IST on the EWB-01, the "generated" email, the CSV export, the API and the extension form. `ewb_date` is the Indian date. A live bill keeps the validity and date the portal returns; only a demo bill has them worked out by the application. Bills raised before this change had their validity counted from the UTC date and stored as 23:59:59, meaning the end of that day in India; the migration moves them 5 hours 30 minutes earlier so they end at 23:59:59 IST, and sets their `ewb_date` to the Indian date they were raised on.

A restore from a backup older than 3.4 also converts e-way bill expiry from IST to UTC.

**One live bill per invoice.** A bill is live when it is stored as Active, is not in the Bin, and its validity has not passed. The invoice page, the new-bill page, the list of invoices awaiting a bill, and invoice cancellation all use this meaning. A bill past its validity reads as Expired straight away, so the invoice can get a new bill and can be cancelled, but it stays stored as Active so that it can still be extended. When a new bill replaces it, it is stored as Expired in the same transaction as the new bill. If the portal refuses a second bill on the same document number (NIC error 604), its message is shown and nothing changes; extending the existing bill is then the way to keep the goods covered. Part-B updates are refused for expired or cancelled bills; cancellation uses a 24-hour window implemented in code.

**Extending validity.** Rule 138(10) allows an extension from eight hours before to eight hours after a bill expires, when the goods have not reached their destination. The Extend action on the E-Way Bills list is offered only within that window, including on a bill that already reads as Expired, and never on a cancelled bill or one a newer bill has replaced. It asks for the reason (natural calamity, law and order, transshipment, accident, or other), remarks, the goods' current place, state and PIN code, the remaining distance, and whether the consignment is in movement (with the vehicle or transport document) or in transit (waiting on the road, in a warehouse or elsewhere, with its address). The request follows the portal's `EXTENDVALIDITY` API. Each extension is kept as its own row in the bill's history, the bill moves to the new validity, and an audit entry is written. A demo bill is extended locally, with the new validity worked out from the remaining distance.

Extensions are unavailable once the associated invoice is cancelled.

The organization threshold controls the dashboard count of invoices above that value without a live bill. It does not hide lower-value invoices from the generation picker, and does not prove the selected consignment legally requires a bill.

The NIC client generates demo bills locally when `NIC_EWB_API_URL` is not set. When a portal is configured, a portal that times out, fails or answers unexpectedly is shown as an error and nothing is recorded; it never falls back to a demo number. Each bill records the mode that issued it (`portal_mode`); demo bills carry a badge on screen, a "DEMO – NOT FILED" watermark and banner on the printed/emailed document, a "[DEMO]" email subject, and "Demo (not filed)" in the CSV export. Cancel and Part-B follow the bill's own mode. The payload still contains sample address, GSTIN, and transport fallback values; review payload completeness before live transport operations.

Moving an e-way bill to the Bin only changes this application's records. It does not call the cancellation API. Use the cancellation action when the external bill needs cancellation.

## 10. Recurring billing

A recurring profile connects a client, title, item data, frequency, next run date, status, and an automatic-email flag. Supported frequencies are Monthly, Quarterly, and Annually; profiles can be Active or Paused.

The scheduled sweep is designed to find active due profiles and queue one job per profile. The billing operation creates a Draft invoice for every due cycle, including missed cycles after downtime or a pause. Each invoice uses its scheduled date, names the cycle in its remarks, and applies the client's payment terms from that date. The invoices and the next run date are saved in one transaction. The invoice keeps a snapshot of the client's billing city and PIN code for GST e-invoicing. An enabled automatic-email flag queues delivery after creation when the client has an email address. The daily sweep runs once for each active business, and each profile job bills in the profile's own business; archived businesses are not billed.

Paused/binned profiles and profiles whose clients are binned are skipped. Binning a profile retains its schedule; restoring it can make it immediately due. Manual running and scheduled jobs share the same profile-processing function. Job uniqueness reduces repeated queue insertion, but overlapping manual processing is not a substitute for an accounting review of generated invoices.

Item data is stored as JSON text. If it is missing, empty, or invalid, the current implementation substitutes a default title-based service line with a rate of 10,000 in the business currency, HSN/SAC `998314`, quantity 1, and 18% GST (or the default VAT rate under VAT). Review the item data before enabling a real profile; the profile changeset does not validate that JSON as invoice lines when the profile is saved.

The start date sets the intended billing day. Select **Bill on the last day of the month** to use month-end, starting in the month you select. A profile scheduled for the 31st runs on February 28 or 29 and returns to the 31st in March. Quarterly and annual profiles follow the same rule in their target months. To set a new billing day, select **Change date** beside the profile's next run date and save a different date. The same dialog has the month-end option; it starts ticked for a profile that bills on the 31st, so untick it to move such a profile to an earlier day. Pausing and other edits preserve the intended day. Existing profiles and older backups use the day of their saved next run date as the starting value.

A run that finds several missed cycles bills all of them at once, in date order, and moves the next run date past today. This happens after downtime and after restoring an overdue profile from the Bin. Reactivating a paused profile is different: the cycles that fell due while it was paused are skipped, and the next run date moves to the first billing date on or after today, on the same billing day. For example, a monthly profile billed on the 15th, paused on 10 January and reactivated on 20 March, next bills on 15 April. To bill the skipped cycles after all, use **Change date** after reactivating to set the earliest one; the next run then catches them up. Each catch-up invoice's remarks give the period it covers (from its date to the day before the next cycle), and the run posts one warning to the notification bell naming the profile and the date range. Catch-up invoices take the next invoice numbers, so they can be numbered after invoices with later dates, and an invoice can be dated in a period whose GST return is already filed; review them before filing or sending. With automatic email on, each one is emailed to the client. There is no configurable catch-up or proration policy.

A run that cannot bill a profile, for example because a line item is invalid, leaves the next run date where it is, records the failure and its reason on the profile, and posts a warning to the notification bell. Retries on the same day, in the business's time zone, count as one failure. After failures on three different days the profile is paused automatically, the list shows it as **Paused (Circuit Breaker)** with the reason, the bell shows an error, and the audit log records it. A successful run clears the count. Fix the cause, then reactivate the profile. Unlike a profile you pause yourself, it keeps its next run date, because the cycle that failed was never billed: the next run bills it and any cycles that fell due since, as a catch-up. To start later instead, use **Change date** before reactivating. **Run Pending Now** reports how many profiles were billed, failed, and skipped.

## 11. Credit and debit adjustments

An invoice can have a separately stored Credit or Debit note with a reason, amount components, note number, note date, client, source invoice, and Issued/Cancelled/Applied status.

A note cannot be raised on a Cancelled invoice or one in the Bin. A credit note can be at most what is left to credit on its invoice: the invoice total, plus its debit notes, less the credit notes already raised on it. Cancelled notes do not count. A debit note has no such limit. The invoice's row is locked while a note is raised, so two notes raised at once cannot together credit more than the invoice. The note form shows how much can still be credited and fills it in as the amount.

An amount left out defaults to what can still be credited, or for a debit note, to the invoice total. A taxable value or tax left out is taken from the total in the invoice's own proportion, so the three always add up.

When credit notes leave nothing to credit on an invoice that is not Paid, the invoice becomes **Credited**. A Credited invoice owes nothing: it cannot be paid, given a payment link, or cancelled, since its notes already reverse it, and a late Razorpay payment for it is flagged for refund. It can still be e-invoiced, and keeps the Credited status. A debit note on a Credited invoice makes it owed again, as E-Invoice Generated if it has an IRN, or Draft otherwise. A fully credited Paid invoice stays Paid, and the credit is the client's to use.

Credit and debit notes each run their own consecutive series, as Rule 53 of the CGST Rules requires: `CN-0001`, `CN-0002`… and `DN-0001`, `DN-0002`…. The prefix and next number of each are set in Settings → Invoice, and they share the invoice padding and the date tokens; a `{FY}` prefix starts a new series each financial year, by the note's date. A note's number is allocated the same way an invoice's is, with the settings row locked, so notes raised at the same moment never share or skip a number. The number cannot be typed in or sent through the API. If a stored prefix would produce a number longer than 16 characters, the note is refused rather than issued, and the counter does not move.

The note date is the day the note is raised in the business's timezone (IST for an Indian business), so a note raised at 00:30 IST on the 1st is dated the 1st. The GSTR-1 export reports notes by this date, as `nt_dt`, and in this date's month.

API clients can download a PDF for either note type, including notes created through the API. It includes supplier and recipient billing details, the original invoice reference, note reason, and GST, VAT or reverse-charge details. New notes keep a tax snapshot. Older GST notes without a saved split show the stored GST total, or the separately stored reverse-charge amount when present. The recipient's billing address requires `clients:read`. See the [API guide](api.md).

A note on a VAT invoice keeps that invoice's regime, and its VAT is split across the invoice's rates in the same proportions.

A non-cancelled Credit note reduces outstanding receivables, while a Debit note increases them. Once an invoice is paid, the application keeps the balance used to settle it. Notes included in that settlement count once. Later notes affect the same client's balance, which stays at zero or above. Notes on cancelled invoices are left out. These notes do not execute a Razorpay refund, move money, or create a general-ledger posting. The separate note records are also distinct from choosing Credit Note or Debit Note as an invoice document type.

## 12. Dashboard, exports, and return data

The dashboard reads saved invoices to present invoice counts, billed values, open receivables, a six-month tax trend, status distribution, a tax summary by tax type and the top clients by invoice value for the current financial year (1 April to 31 March; the calendar year for a VAT business), and the compliance calendar. There is no separate Reports page; the dashboard replaced it. Headline values should be interpreted according to their queries: billed value is not the same as cash collected, and a Draft is already a saved numbered document. Monthly tax queries, the tax summary and top clients exclude Cancelled invoices; active-list totals also exclude the Bin. Open receivables are the sum of the client balances, plus unpaid invoices with no client, rather than a payment installment ledger.

The dashboard's Export menu downloads the same period as a GST tax summary or a sales register CSV. Both come from `/reports/export`, which defaults to that period and also accepts date range (`This Month`, `Last Month`, `This Quarter`, `This Financial Year`, `This Year` for the calendar year, or `All Time`), report type, invoice status, client name, and GSTIN parameters; the same filtered query drives the dashboard's tax summary and top clients. Large CSV exports stream rows rather than loading the entire report into a browser process.

Report types accepted by the export (`report_type`) need to be read with their current implementation:

| Report choice | Current behavior |
| --- | --- |
| Sales Register / All Reports | Filtered saved invoices. |
| Tax Liability | Further restricts to E-Invoice Generated invoices. |
| ITC Summary | Further restricts invoice rows to those with zero cess. There is no purchase/input-credit ledger behind this view. |

When any invoice in the period charged VAT, the dashboard adds VAT to its tax trend and its tax summary shows VAT by rate, and the sales register CSV adds a VAT column, with the tax-number column headed "GSTIN / VAT No.". After Grand Total, the sales register has a Reverse Charge column (Y or N) and the recipient's tax under reverse charge as RC CGST, RC SGST, RC IGST and RC Cess. Total Tax and Grand Total count only the tax charged on the invoice. The sales register also adds one column per custom invoice field.

General report sums combine taxable value and tax, rather than necessarily matching rounded grand totals. Client filtering uses the stored client name; separate clients with the same name can be combined in that view. The tax summary leaves Cancelled invoices out unless the status filter is Cancelled; the sales register lists them with their status. Choose a status explicitly when the business question needs to exclude Drafts.

GSTR-1 export is not available to a VAT business, and there is no VAT return export. It uses the tax regime stored on each document to include GST invoices and notes. It generates a JSON file for a selected `MMYYYY` period with these tables:

- **Table 4 (B2B):** invoices to registered buyers, by GSTIN, with the reverse-charge flag taken from the invoice.
- **Table 5 (B2CL):** inter-state invoices to unregistered buyers above ₹1,00,000, or above ₹2,50,000 for invoices dated before 1 August 2024.
- **Table 6A (EXP):** exports, meaning an invoice with export type `EXPORT_WITH_PAY` or `EXPORT_WITHOUT_PAY`, or the form's "Export Invoice", to a buyer with no GSTIN. A buyer with a GSTIN is in India, so that invoice stays in Table 4. The API's export type says WPAY (IGST paid) or WOPAY (under a LUT or bond); the form's "Export Invoice" is WPAY if it charges IGST and WOPAY if not. A foreign-currency export is converted to rupees at its own exchange rate, line by line, with the rounding on its largest line so the lines add up to its converted totals.
- **Table 7 (B2CS):** all other consumer sales, by place of supply, rate and supply type.
- **Table 9B:** credit and debit notes, by note date. Notes on Table 4 invoices go in CDNR. Notes on Table 5 invoices go in CDNUR as B2CL, and notes on exports go there as EXPWP or EXPWOP, converted at their invoice's exchange rate. Notes on Table 7 sales have no row of their own; they are netted into Table 7.
- **Table 12 (HSN):** by HSN/SAC code and rate, reported separately for B2B and B2C (exports under B2C), with IGST, CGST and SGST. It is net of notes, and services (SAC codes starting 99) report no quantity.
- **Table 13:** the document number ranges used in the month, by series. Cancelled and binned invoices are counted as cancelled.

A note stores only its totals, so its rates and HSN codes are taken from its invoice and scaled to the note's taxable value and tax. Every table is built from the same line amounts, so Table 12 adds up to Tables 4, 5, 6A, 7 and 9B. Within each buyer category, Table 12 groups goods by HSN, tax rate, and unit quantity code. Services use NA and report zero quantity. Cess is always zero. The export leaves Cancelled and binned invoices out of the supplies, but includes Draft invoices because they already hold a number. A line with no HSN/SAC code is reported under 998311. The export is refused, naming each document and what to correct, when an export in the period would be filed wrong: it charges CGST or SGST, it is marked as without payment but charges IGST, or it is in a foreign currency with no exchange rate or the default rate of 1. A note on such an export, or a taxed note on an export that charged no tax, is refused the same way. A VAT invoice is never an export here. Review the file with the responsible accountant before submission. Downloading it neither submits a return nor records a filing acknowledgement.

## 13. Compliance calendar and HSN/SAC reference

The compliance page generates a calendar from code-defined rules for GSTR-1, GSTR-3B, CMP-08, GSTR-9, and GSTR-9C. Financial years run April through March in this implementation.

The tracked set depends on organization registration settings: a VAT business tracks no GST returns, even with a GSTIN left in its settings; no GSTIN yields an empty tracked set; composition settings select the quarterly composition row instead of monthly regular returns; annual rows are also generated. The dashboard currently uses the broader calendar function, so it can display obligations different from the registration-filtered page/reminder set.

A return is Pending until its due date and Overdue after it, until someone marks it filed. Owners and staff do this from the return's detail panel with **Mark as filed**: they enter the date it was filed (today or earlier, not before July 2017), and optionally the 15-character ARN from the GST portal and a note. The return then shows Filed with that date, counts as filed in the summary and the Filed filter, stops raising reminders, and drops out of synced calendars. **Undo** in the same panel puts it back to Pending or Overdue, and its reminders and calendar event return. Both actions are recorded in the audit trail with who did them, the return, the period, the date and the ARN.

Marking a return filed is a record kept in this application, not a check against the GST portal: nothing is fetched from or sent to GSTN, and the app does not verify the ARN. Filings are allowed for this financial year's and last year's returns. Overdue notifications sent before a return was marked stay in the inbox.

Owners and staff can add their own tasks and reminders to the page. These are stored, can be edited, completed and deleted, and post one notification when their reminder falls due, whatever the filing-reminder setting says. Calculated GST obligations cannot be edited or deleted; marking them filed is the only change they take.

Completing a repeating task or reminder creates its next occurrence in the same save. An unrelated reminder can share the title and due date. Reopening and completing an occurrence again keeps the successor it already created.

Owners can send tasks and deadlines to Google Calendar or a CalDAV server, or publish a private feed URL that any calendar app can subscribe to. This is one way: changes made in the calendar do not come back, and disconnecting leaves events already sent in place. Removing or demoting the owner who connected Google Calendar or CalDAV disconnects their calendar from that business, and Google is asked to revoke the access it granted. A sync already running stops before its next request to the calendar. The feed URL works without signing in, so treat it like a password and regenerate it if it leaks. If the owner who created the feed URL is removed or demoted, the link keeps working but Settings › Integrations asks the remaining owners to create a new one.

The HSN finder is for India GST rates and is hidden for a VAT business. It searches a compiled, curated set of goods/service codes by keyword or code prefix and displays its stored rates, category, effective date, and source label. It is not a live government master lookup, and a missing result does not establish that a code does not exist. Application format validation and reference data should be reviewed against the requirements applicable to the actual transaction.

## 14. Invoice designs and branding

Settings → Customization lists invoice designs and supports creating/duplicating, choosing a default, editing, archiving, and restoring templates. The design editor stores layout XML, including document blocks and page/text choices. Company-logo upload is handled separately from template layout storage.

**New design** opens a gallery of starting points: Blank, Classic, Modern, Minimal, Compact and Letterhead. Besides the standard blocks, a design can hold repeatable custom-text and spacer blocks, a Payment details block (UPI ID, an optional UPI QR code carrying the amount and invoice number, and the bank details from Settings → Invoice), an image block for a stamp or seal, and a Custom fields block that prints the invoice fields marked "Printable on invoices". Printable invoice-line fields appear as extra item-table columns when a line holds a value. On a VAT invoice the document prints "VAT No. / TRN" in place of GSTIN, the VAT rate on each line, and VAT in place of the CGST/SGST/IGST lines, with a VAT summary by rate when the invoice mixes rates. A Saudi invoice prints any design with what ZATCA requires added at print time, without changing the saved design: the bilingual title in place of the design's heading text, the seller block (and, on a standard invoice, the buyer block) with address and VAT number, the invoice number and date, Arabic beside each default label, and the QR code after the totals. Missing blocks are added full width below the heading, and the "Type" line is left out because the title says it. A label whose text the business has rewritten prints as written, with no Arabic, since the editor cannot know its translation. The design pad shows a note saying so; its canvas and the design thumbnails show the saved design. The Page panel adds a border (hairline or accent band), a watermark (the invoice status or custom text) and a letterhead background image with its fit, opacity, and top/bottom space so the printed text clears the letterhead's header and footer.

**Import** accepts either a design file (`.xml`, up to 256 KB, as produced by each design's **Export** link) or an image of the business's own invoice or letterhead (PNG/JPEG). A design file is checked against the same block and option list as the editor; a file that is not a QuantumBilling design is refused. An image creates a new Letterhead design with that image as the background and opens it in the editor for adjustment. Images uploaded for designs belong to the business that uploaded them and are not served to, or importable by, other businesses.

A template is archived when deleted so existing invoice references remain meaningful. It can be restored from the Bin. A template referenced by invoices cannot be permanently purged; a restored design does not automatically become the default.

Test the preview and PDF after a design change. The layout is snapshotted onto invoices, while live logo/accent behavior can affect earlier documents as described in the invoicing section.

## 15. Notifications, audit trail, and integration events

The in-app bell stores events for invoice creation, payments, e-way bills, filing reminders, and delivery failures. It updates connected screens through PubSub. Notifications can be deduplicated by a producer-supplied key, and the bell presents the latest entries plus an unread count.

Read state is shared by the business rather than per user: marking a notice read clears it for colleagues using the same business feed. Business PubSub topics include the selected schema, so one firm's subscribed workspace does not receive another firm's invoice or notification feed. Pages opened before a business is selected receive an empty bell. Notices produced by background jobs, such as compliance reminders and final email-delivery failures, go to the feed of the business the job ran in.

Audit entries record selected business/security actions with resource identifiers, details, and optional actor/IP information. This is an operational activity trail, not a complete immutable financial event ledger. A maintenance job defines pruning of audit records according to the configured retention; email and webhook ledgers use 90 days. Read notifications can be pruned after 90 days; unread ones are retained. The pruning and compliance-reminder jobs run daily for each active business, using that business's own retention and reminder settings.

Outbound `invoice.created` and `invoice.paid` events are queued for delivery to a configured webhook endpoint. The webhook URL is checked against internal/private destinations, and a signing secret can authenticate deliveries. These payloads are integration summaries; some amount fields retain whole-rupee compatibility rather than exposing every stored paisa. They do not carry custom fields: a consumer reads those from the API using the record named in the event. Each delivery uses the webhook URL, signing secret and ledger of the business that produced the event. See [Configuration](configuration.md) and [Technical architecture](technical-architecture.md) before building a consumer.

## 16. Bin, restoration, and backup

The Bin at `/bin` brings together deleted invoices, quotations, clients, e-way bills, recurring profiles, and archived invoice designs. A normal delete leaves the underlying row available for restoration. Active lists, lookups, reports, and public invoice lookup exclude binned invoices.

Restoration can fail when a business identity was reused: another client may now hold the same GSTIN, or an invoice may have acquired another live e-way bill. Permanent deletion is only offered for records already in the Bin. Purging an invoice cascades its related invoice items, notes, and e-way bills; referenced templates and clients linked to credit notes have additional restrictions.

Backup export writes versioned JSON (version 3.5) containing organization data with the tax regime and quotation validity, each series' numbering counters, custom field definitions, VAT rates, clients, templates, quotations/items, invoices/items (with the quotation each was converted from), e-way bills with their Part-B history and validity extensions, recurring profiles, notes, compliance tasks, returns marked filed, and audit entries, with each record's custom field values. It retains Bin state and stored document values. Older backup files still restore; their records come back as GST with no custom field values, and a file from before 3.3 restores with no quotations. A file from before 3.5 has no numbering counters: each series continues from the next number saved in its settings. A restored quotation keeps its number, Bin state and client link, so a link already emailed keeps working. A restored invoice keeps its creation time, which a Saudi invoice's QR code carries. A file from before Saudi QR support gives its VAT invoices the business's VAT country, as the upgrade did. Restore replaces those business records in a transaction and resynchronizes identifiers; it is a replacement operation, not a merge or import of a few customers.

Credential values are omitted from the backup file. Accounts, authentication sessions, and two-factor enrollment are not exported/restored. Notifications, mail/webhook ledgers, Oban jobs, and logo file bytes are also outside the business JSON. Preserve the deployment database and upload storage separately when a complete installation recovery is required. Restoring a backup into a different business copies the images it names under that business, so deleting them in the original business does not break the restored one; an image file already gone is left as a broken path. Images no business uses are deleted weekly, so an old backup can name images that no longer exist. Reconfigure credentials and verify logo availability after moving data to a new environment.

Backup download and restore are both owner-only. The download route requires an owner, and the Settings page's `restore_backup` event (`QuantumBillingWeb.SettingsLive`) refuses anyone who is not an owner of the business; the "staff cannot send the restore event from another section" test in `test/quantum_billing_web/pentest_test.exs` covers it. Restore's raw SQL qualifies the current business schema when resynchronizing identifiers.

## 17. Suggested operating sequence

1. Complete installation and environment configuration, provision an owner, and verify sign-in and email behavior.
2. Choose the correct business from the business menu, then configure its legal/business identity, currency, tax regime (GST details, or VAT number and rates), invoice numbering, terms, and branding. Add any custom fields before staff start entering records.
3. Add and verify clients, particularly registration type, place/state, addresses, and contact email.
4. Create an invoice, review each item and tax percentage, then verify totals, numbering, and PDF.
5. Share or email the customer document. Use live integrations only after confirming the environment is not producing sandbox artifacts.
6. Generate required transport documents and registration requests, then verify the real portal outcome independently when using live operations.
7. Review payment events, outstanding balances, and any rejected-payment notifications.
8. Review recurring profiles before their due dates, check generated Drafts, and investigate failed background jobs or mail.
9. Export reviewed report/return data for accounting work, mark each return filed once it is filed on the GST portal, and keep the portal's acknowledgement as filing proof.
10. Keep tested database/upload backups in addition to business JSON exports and use the Bin before permanent deletion.

## 18. Current implementation limits

The main boundaries to account for during acceptance testing are:

- Business schemas, membership-based roles, authenticated business selection/switching, team screens, business-scoped PubSub, public slug routes, payment callbacks, business-aware background jobs and sweeps, and installation security settings are implemented. Deleting a business (as opposed to archiving it) is not.
- Demo IRNs and e-way bills are generated locally and are not filed. They are labelled as demo wherever they appear; Settings → Integrations shows the current mode of each portal.
- Compliance dates and HSN rates are static application rules, returns are marked filed by hand rather than read from the GST portal, and exports are files rather than submission workflows.
- Cess/TDS, complete multi-currency/export accounting, purchase ITC, bank reconciliation, inventory, and a general ledger are not implemented as complete business systems.
- VAT covers invoicing, rates, credit notes and reports. There is no VAT return filing, and no currency conversion. Saudi Arabia has ZATCA Phase 1 (the QR code and the Arabic invoice, see [Saudi Arabia: ZATCA Phase 1](#saudi-arabia-zatca-phase-1)); no other VAT country has e-invoicing.
- Standalone credit and debit note records from Saudi businesses have a general-purpose API PDF. It includes the original invoice reference and reason, while the Saudi bilingual layout and Phase 1 QR code are available only through the invoice renderer. Saudi invoices using the Credit Note or Debit Note document type still need a printed reference to the original invoice and a reason.
- ZATCA Phase 2 ("integration": UBL 2.1 XML, the cryptographic stamp, the invoice hash chain, and clearance or reporting through ZATCA's Fatoora platform) is not implemented. Saudi invoices billed in a currency other than SAR do not include a QR code. An Arabic speaker and the business's tax adviser should check the Arabic labels and the fields printed against ZATCA's guidelines before relying on them. KWD, BHD and OMR work only under VAT, so a business in Kuwait, which has no VAT, can't be set up yet, and there are no three-decimal GST export invoices.
- Custom fields extend the six existing record types. There are no custom record types, no field that links to another record, and no custom fields in webhook payloads or on credit notes and e-way bills in the API.
- Quotations can't be converted, edited or deleted through the API; it lists, reads, creates, emails, accepts and declines them. Their client links have no expiry of their own beyond Valid Until.
- Recurring profiles substitute a fixed default line for absent/invalid items; profiles need explicit review before use with real customers.
- Credit and debit notes raised before the note series existed keep their original numbers, such as `CN-INV-0001-5762`. These are often longer than 16 characters, so the GST portal rejects them, and they are left unchanged because they are part of the record already issued. Their note date was set from when they were saved, converted to IST. A business that reported such notes should correct them with its accountant, in the next GSTR-1 or by amendment.
- A business whose stored invoice prefix already makes numbers longer than 16 characters can keep raising invoices, but must shorten the prefix or padding before Settings → Invoice will save again. Credit and debit notes are refused until their series fits.
- Receivables track whole invoice Paid/unpaid state plus notes, rather than partial payments, refunds, settlement fees, or allocation of overpayments.
- Role restrictions are not field-level permissions; backup restoration requires the access check called out above.
- Business JSON is a selective data backup and does not contain the whole deployed installation.

These limits come from the current source, including places where module comments describe earlier placeholder behavior that the implementation has since replaced. Treat executable context functions, schema fields, route guards, and worker code as the source of truth when extending the business workflow.

## 19. Source map

| Business area | Primary source |
| --- | --- |
| Businesses and membership | [businesses.ex](../lib/quantum_billing/businesses.ex), [accounts.ex](../lib/quantum_billing/accounts.ex), [scope.ex](../lib/quantum_billing/accounts/scope.ex), [business_picker_live.ex](../lib/quantum_billing_web/live/businesses/business_picker_live.ex), [business_controller.ex](../lib/quantum_billing_web/controllers/business_controller.ex) |
| Pages and access scopes | [router.ex](../lib/quantum_billing_web/router.ex), [user_auth.ex](../lib/quantum_billing_web/user_auth.ex) |
| Organization settings | [settings.ex](../lib/quantum_billing/settings.ex), [organization.ex](../lib/quantum_billing/settings/organization.ex), [installation_settings.ex](../lib/quantum_billing/installation_settings.ex) |
| Clients | [clients.ex](../lib/quantum_billing/clients.ex), [client.ex](../lib/quantum_billing/clients/client.ex) |
| Invoice creation and money | [invoices.ex](../lib/quantum_billing/invoices.ex), [invoice.ex](../lib/quantum_billing/invoices/invoice.ex), [invoice_item.ex](../lib/quantum_billing/invoices/invoice_item.ex), [money.ex](../lib/quantum_billing/money.ex), [currency.ex](../lib/quantum_billing/currency.ex) |
| Quotations | [quotations.ex](../lib/quantum_billing/quotations.ex), [quotation.ex](../lib/quantum_billing/quotations/quotation.ex), [quotation_item.ex](../lib/quantum_billing/quotations/quotation_item.ex), [quotation_layout.ex](../lib/quantum_billing_web/invoice_doc/quotation_layout.ex), [quotations live views](../lib/quantum_billing_web/live/quotations/), [document_form_components.ex](../lib/quantum_billing_web/components/document_form_components.ex) |
| Tax regimes and VAT | [tax.ex](../lib/quantum_billing/tax.ex), [eu_rates.ex](../lib/quantum_billing/tax/eu_rates.ex), [gst.ex](../lib/quantum_billing/tax/gst.ex), [vat.ex](../lib/quantum_billing/tax/vat.ex), [tax_rates.ex](../lib/quantum_billing/tax_rates.ex), [gst_only.ex](../lib/quantum_billing_web/gst_only.ex) |
| Custom fields | [custom_fields.ex](../lib/quantum_billing/custom_fields.ex), [field_definition.ex](../lib/quantum_billing/custom_fields/field_definition.ex), [custom_field_components.ex](../lib/quantum_billing_web/components/custom_field_components.ex), [data_model_live.ex](../lib/quantum_billing_web/live/settings/data_model_live.ex) |
| Registration and e-way bills | [e_invoice.ex](../lib/quantum_billing/e_invoice.ex), [irp_client.ex](../lib/quantum_billing/e_invoice/irp_client.ex), [e_way_bills.ex](../lib/quantum_billing/e_way_bills.ex), [nic_client.ex](../lib/quantum_billing/e_way_bills/nic_client.ex) |
| Payment and delivery | [payments.ex](../lib/quantum_billing/payments.ex), [razorpay_client.ex](../lib/quantum_billing/payments/razorpay_client.ex), [mail.ex](../lib/quantum_billing/mail.ex), [payment_webhook_controller.ex](../lib/quantum_billing_web/controllers/payment_webhook_controller.ex) |
| Recurring and adjustments | [recurring.ex](../lib/quantum_billing/recurring.ex), [credit_notes.ex](../lib/quantum_billing/credit_notes.ex) |
| Reporting and compliance | [reports.ex](../lib/quantum_billing/reports.ex), [compliance.ex](../lib/quantum_billing/compliance.ex), [filing.ex](../lib/quantum_billing/compliance/filing.ex), [gstn_exporter.ex](../lib/quantum_billing/compliance/gstn_exporter.ex), [hsn_finder.ex](../lib/quantum_billing/hsn_finder.ex) |
| Designs and recovery | [templates.ex](../lib/quantum_billing/templates.ex), [bin_live.ex](../lib/quantum_billing_web/live/bin/bin_live.ex), [backup.ex](../lib/quantum_billing/backup.ex) |
| Notifications and retention | [notifications.ex](../lib/quantum_billing/notifications.ex), [events.ex](../lib/quantum_billing/events.ex), [audit_prune_worker.ex](../lib/quantum_billing/workers/audit_prune_worker.ex) |
