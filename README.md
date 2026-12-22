# RetinaOC Assistant (Mac)

One app in place of three: **Copay Predictor**, **Referral Letters** and **ChartFiler**.

* The main window is the day's schedule with each patient's estimate (Copay Predictor).
* The arrow beside a visit opens the **codes** behind the estimate and a row of **document buttons**:
  Referrer Letter, Referral Request, DMV Form, Work Excuse, Low Vision Referral, Surgical Packet, Handouts
  and Drug Authorization.
* The chart filing part (ChartFiler) works in the background. Its window opens by itself when a PDF is
  put in the watched folder, and otherwise stays out of the way.

**Status: not yet built on a Mac.** There is no Mac where this was written. What was checked:

| Part | How it was checked |
|---|---|
| Estimating rules and history file reader | Compiled with Swift 5.10 on Linux; 20 unit tests pass |
| Letter wording, recipients, NPI parsing, fax address, sent log | Compiled on Linux; `LetterSelfTest` passes (218 checks, including the visit documents: form variables, the referral directory, the short letters) |
| Document reading rules (EOBs, prior authorizations, cards, surgery-center matching) | Compiled on Linux; `FilerSelfTest` passes (136 checks) |
| The shared sign-in, the three DrChrono clients, Gmail client | Compiled on Linux; never run against the real services |
| App logic (schedule, letters, referrers, folder watching, first-launch copy of the old apps' files) | Type-checked on Linux against stand-ins for the Mac-only pieces; the first-launch copy was run against a made-up folder |
| Screens | Type-checked on Linux against a loose stand-in for SwiftUI, which checks that they use the app's own code correctly but not Apple's exact rules |
| PDF layout, form filling, printing and OCR, Keychain, sign-in callback, notifications, menu bar item | Syntax-checked only |

So the first `./build_app.sh` may stop on errors in the screens. Send the error text back and they get fixed.

## Build (on the Mac)

```
xcode-select --install        # once, if Apple's developer tools are not installed
./build_app.sh
```

The script runs the self-tests, then builds `RetinaOC Assistant.app` into the **Applications folder
inside your home folder** (`~/Applications`). Nothing is built inside the project folder: the compiler's
working files go to `~/Library/Caches/DrChronoFrontDeskAssistant-build`, because a project kept in Google
Drive or iCloud cannot be built in place.
The app was called DrChronoFrontDeskAssistant before. Its saved sign-ins and data are kept, and the old app in
`~/Applications` is replaced.
After each rebuild macOS asks once more whether the app may use its Keychain items: choose Always Allow.
The first time it opens, allow its notifications when macOS asks.

## Moving over from the three apps

1. **Quit Copay Predictor, Referral Letters and ChartFiler, and stop using them.** Take ChartFiler out of
   Login Items if "Open at login" was on. Two apps watching the same folder would both pick up a PDF.
   Let ChartFiler finish any file it is working on first.
2. Open this app. On first launch it **copies** what the old apps kept on this Mac (the old files are left
   as they are):
   * Copay Predictor: the claim history behind the estimates, the excluded codes and its settings.
   * Referral Letters: the address book, each patient's recipients, the record of what was already faxed
     (so no visit is faxed twice), the letter wording and the chosen note fields.
   * ChartFiler: its settings (folders, surgery centers, test patient) and its record of what was already
     filed (so nothing is uploaded twice), with the Not Filed, Prior Auths and Insurance Cards lists.
   * The DrChrono client ID and secret, if Copay Predictor or Coding Cleanup has them, go into this app's
     Keychain.
3. **Sign in once** (Settings > Sign-In): DrChrono, and Google for faxing. Sign-ins are not copied; the Google
   client ID and secret have to be pasted in again.

The copy happens once. `migrated.json` in the app's folder lists what was copied.

## Sign-in

* One DrChrono sign-in serves all three parts. Use the same API application as before; its redirect URIs
  must include `http://localhost:8765/callback`. Do not sign in while Coding Cleanup is signing in: they
  share the port.
* The sign-in asks for the permissions the app uses by name, including `settings` (needed to read the
  names of Vital Flowsheet entries). After updating from a build that did not, sign out and in once. The app reads
  appointments, clinical notes, patients, billing, doctors and offices; chart filing also writes documents,
  tasks, EOB records, billing notes and patient insurance. Sign in as a DrChrono user with **Manage
  Patients**, **Access Billing**, **Show Billing Tab** and **Access Scheduling**.
* **Run the Check** makes one read of each kind; everything should say `200 OK`. A `403` means the
  signed-in user lacks a permission.
* Google: a Desktop-app client ID and secret, signed in as the fax sender (`admin@retinaoc.com`) or as an
  account that has it as a verified alias. The only permission is sending mail.

## The main window

* One row per appointment. Icon: closed lock (note locked, using the codes billed), open lock (not locked,
  using predicted codes), green arrow (already billed). **Prior balance**, **Today** and **Total** are
  colour-coded from blue (small) to red (large).
* The rows show the estimates only. The **arrow** opens:
  * **Codes**: each code with copay, deductible, coinsurance and what the estimate rests on. The **x** leaves
    a code out of the estimate; the reload arrow puts it back.
  * **Documents**: one button for each kind of document (next section).
* The toolbar also has the date, the **History** menu (upload or download the past claims the estimates
  rest on), auto-refresh and Settings.

## Documents

Each button under a visit makes one document for that patient. When the PDF is ready it is shown with
**Print**, **Save to PDF**, **Email**, **Save to Chart** (uploads the PDF to the chart's Documents) and
**Done**. Use any of them, in any order; Done closes the window, and nothing leaves the Mac before a button
is clicked. Email and fax ask first.

* **The form can be edited on screen.** Click a box in a fillable PDF to type in it or correct what was
  filled in. What is on screen is what is printed, sent and saved.
* **What leaves the app is a plain PDF.** Whatever was typed into a form's boxes is made part of the page, as
  when a form is printed to PDF, so DrChrono, Nextiva and any PDF reader open it without trouble. The copy
  that leaves can no longer be filled in; the form on screen still can.
* **Printing, emailing or faxing also saves a copy to the chart**, once, for every kind that has Save to
  Chart (all but the Surgical Packet and Handouts). Save to Chart is still there for filing without sending.
* **A form with a place to go has a button for it.** Settings > Documents gives each form a place it is sent
  to, by **fax or email**; for the Surgical Packet and Drug Authorization each surgery center and insurer
  has its own. The finished form then shows "Fax to …" or "Email to …".

| Button | What it makes | Notes |
|---|---|---|
| **Referrer Letter** | The visit summary for the patient's referrers, as before | Greyed out until the note is locked. Recipients and **Add Referrer…** are in the letter window. **Fax** sends it; **Print, Save, Email…** gives the other choices. After faxing the button reads "(faxed)". |
| **Referral Request** | A letter to the patient: "You are being referred to" the doctor picked, then "You may also see" two others | Pick the doctor by name, specialty, city or ZIP, or use the Referrer Letter's picker (address book, NPI lookup, type in); tick a group (Hoag Medical Group, Mission Heritage) to see only its doctors. The two others are drawn at random from the same specialty, the patient's own city or ZIP first. **Fax Request** faxes a separate page to the picked doctor only: "We are referring", the patient's details, and a request to contact the patient. |
| **DMV Form** | The DMV form from Settings with the patient's details and visionOD, visionOS, pinholeOD, pinholeOS filled in | The vision values are looked for in the visit's Vital Flowsheet, then in note fields with those names, then in the wording of the note ("VA OD 20/40 PH 20/30 OS 20/25"), and last in the locked note's PDF. Check them on the form before it goes out. The flowsheet needs DrChrono's `settings` permission, which the app asks for at sign-in: after updating from an older build, sign out and sign in again once. |
| **Work Excuse** | "To whom it may concern": seen on the visit date, may return the next day | |
| **Low Vision Referral** | The low vision form from Settings with the patient's details filled in | Finish it by hand and scan it into the fax folder: list the low vision clinic there (Settings > Chart Filer) with "Filed as" set to `Low Vision Referral`, and the scan is faxed to it and filed. |
| **Surgical Packet** | Every form of the picked surgery center, filled in and put one after another | Each center has its own forms, added under its entry in Settings > Documents. No Save to Chart. |
| **Handouts** | The handouts ticked, joined into one PDF | No Save to Chart. |
| **Drug Authorization** | The authorization form with the patient's details and the picked insurance company | A form labelled with an insurer's name is used for that insurer; the unlabelled one for the rest. |
| **After Visit Summary** | The letterhead, "After Visit Summary", the patient and the date, then the same text as the referrer letter (the note fields ticked there, in that order) without the sentences written to a doctor | Works before the note is locked. A copy goes in the chart only when Save to Chart is clicked. |
| **Images** | The scans filed in the chart on the day of the visit whose names match Settings > Documents > "Images to look for" (to start with: OCT Mac, OCT RNFL) | Tick the ones to include. PDFs and pictures are put one after another. Not saved to the chart again. |

**Doctors are written as "Dr."**: a referrer with MD, DO, OD or another doctoral degree after the name is
"Dr. Jane Smith" in the address line and "Dear Dr. Smith:" in the greeting, and the same in a Referral Request.
Anyone else keeps their own letters with no title ("Sam Lee, NP"). An office's name is left as it is.

**After a Referrer Letter is faxed**, a copy is saved to the chart as "Referrer Letter (faxed)" with a last
page recording when it was faxed and to whom. Test faxes are not saved.

**Finding a doctor** (Referrer Letter and Referral Request): one search box takes a name in either order, or
an NPI, followed by a city, a ZIP or a specialty ("nadeem vaidya irvine ophthalmologist"); a specialty
filter appears when the results differ. The state box can be cleared to search everywhere. A doctor typed
in by hand can be given a specialty, an address and a phone number as well as a fax number.

**The Referrer Letter** is kept to one page where it can be: the type shrinks a step at a time until it
fits. Diagnoses are listed by name, without ICD-10 codes, two to a row. The list is tidied as in the coding
cleanup app: a right-eye and left-eye pair becomes one bilateral line, a one-eye line is dropped when the
bilateral one is listed, and for macular degeneration only the most severe stage for each eye is kept (wet
ranks above every dry stage). In the letter window, drag the ticked note fields (or use the arrows)
into the order they are written in. The ticks and the order are remembered by the field's name, so they hold
for every patient; fields with nothing in them are not listed.

**Settings > Documents** holds everything these use:

* **Letterhead and signature**: an image of each, and the name printed under the signature. Every letter
  uses them, the Referrer Letter included. Blank margins are cut away, and from a scan of a whole
  letterhead sheet only the block at the top is used. Without a letterhead image the practice name and
  address from the Letters tab are printed instead.
* **Forms**: add the PDF for each kind. It must be a *fillable* PDF. A box the template already has
  something in (the practice's own details) is never overwritten. **Fields…** lists the form's boxes and
  what goes in each; the app guesses from the boxes' names and you correct it once.
* **Pickers' lists**: the surgery centers and the insurance companies, each sent to by fax or by email.
* **Send the finished form to**: for a form without a picker (DMV, Low Vision), the one place it goes,
  by fax or by email.
* **Handouts**: the PDFs to choose from.
* **More kinds of document**: adds a new button with its own form, no programming needed.
* **Referral directory**: import a list of doctors saved as CSV (columns Name, Specialty, Group, Phone, Fax,
  Address, City, State, Zip in any order). The address book from the Referrer Letters is included too.
  DrChrono's API does not give out its Contacts list, so the doctors come from these two places.
* **Wording** of the work excuse, the referral letters and the email to a patient.

Good to know:

* **Test mode** (Settings > Letters) covers these too: nothing is emailed, faxed to a real number, or
  saved to a chart while it is on.
* **Email** goes out as an ordinary Gmail message from the practice's address with the PDF attached. The
  subject, the text and the attachment's name never carry patient details, but the PDF does, and ordinary
  email is not encrypted end to end.
* **Save to Chart** uploads once for each PDF. If DrChrono does not answer, the app says so instead of
  trying again; look in the chart's Documents before saving again.
* To add a kind that needs its own logic, add an entry to `DocumentCatalog.builtIn` in
  `Sources/LetterCore/Documents.swift` and, if it is not a plain form, a case for it in
  `Documents/DocViews.swift`.

## Keychain prompts after a rebuild

macOS asks for the Keychain password whenever a rebuilt app reads a secret it stored earlier, once for each
item. The app now keeps all of its sign-in details in **one** Keychain item and reads it once per launch, so
a rebuild asks once or twice, not a dozen times. The first launch after this change still asks for each of
the old items, that one time, while it gathers them. If a prompt is refused, the app starts without the
sign-in details and leaves what is stored untouched; quit and open it again to be asked once more.

## Square payments

Off until it is turned on in Settings > Payments, on **one Mac only**. The app then reads the payments
taken in Square every few minutes and enters them in DrChrono's patient payments, each with **Square's
payment ID as the trace number**, the method "Square" (or Cash), and the date it was taken.

A payment is posted **without asking** in two cases only:

* Square's name for the payer (the customer profile, or the name on the card) is exactly one patient, and
  that patient has a **visit that day**. The payment goes on that visit.
* The name is exactly one patient, Square's email or phone is the one on the chart, and exactly one earlier
  visit has a **patient balance of exactly that amount**. The payment goes on that visit.

Everything else waits in the **Payments** window (a toolbar button with the number waiting): no name from
Square, a name that fits nobody or several patients, a patient with no visit that day, or a payment of the
same amount already entered for that patient that day. There a person picks the patient (from that day's
schedule or by name) and what it pays for: the day's visit, an earlier visit with a balance, or the
patient's account with no visit. **Not a Patient Payment** sets one aside; an **Undo** bar appears at once
(Command-Z), and **Bring Back** in the lower list does the same later.

Good to know:

* Only payments taken **after** it was turned on are looked at.
* Each Square payment is entered once. Before posting, the app looks in DrChrono for a payment already
  carrying that Square ID.
* If DrChrono does not answer when a payment is posted, it is marked as unknown and never retried by
  itself. Posting it again is safe, because of the check above.
* DrChrono's API cannot delete or change a payment. A wrong one is corrected in DrChrono.
* Refunds made in Square are not brought in.
* The Square access token is kept in the Mac's Keychain and only ever sent to Square. It needs to read
  payments and customers; the app never writes to Square.
* The DrChrono API application needs the `billing:patient-payment` scope, and the signed-in user the
  "Access Patients Payments" permission.

## Chart filing

Everything ChartFiler did is here: the reading, matching and filing code is ChartFiler's own, unchanged.
Only its sign-in and its settings screen moved (to the Settings window).

* Choose the watched folder in Settings > Chart Filer. Watching starts by itself whenever the app is open
  and signed in. Closing the windows leaves the app running (in the Dock and the menu bar), still watching.
  To get the main window back: click the app in the Dock, or choose Show Schedule Window (Command-0) in
  the app's own menu, or Schedule in the Window menu.
* When a PDF is saved into the watched folder or the fax folder, the **Chart Filer** window opens:
  Activity, Not Filed, Prior Auths and Insurance Cards, as in ChartFiler. A **Chart Filer** button also
  appears in the main window's toolbar while something is waiting for a person. The window is always
  reachable from the Window menu and the menu bar item.
* It starts in **test mode** unless ChartFiler's settings were copied over: it writes to DrChrono only for
  the test patient, shows what it would do for everyone else (purple lines), and moves those files to
  `Simulated (test mode)`.

### What it does with a PDF

1. **Picks it up** as soon as it has finished saving.
2. **Reads it.** Text PDFs are read directly; scans, faxes and rotated pages are read by OCR.
3. **Decides what it is**: an EOB, a prior authorization, an insurance card, or any other document.
   An insurance card takes its own route: see "Insurance cards" below.
4. **Finds the patient(s)** named in it and looks each one up in DrChrono.
   A name alone is never enough. It must be backed by the date of birth, the insurance ID,
   or (EOBs) a visit on the date of service that billed the same procedure code.
5. **Several patients in one PDF**: makes one copy per patient. In each copy every other patient's
   lines are blacked out, and those pages are turned into pictures so the hidden text is gone from the
   file. Each blacked-out page is then read back by OCR; if another patient's name or ID can still be
   read, that copy is not uploaded.
6. **Whenever the patient is identified, it uploads** the PDF to the chart (Documents), tagged `EOB`,
   `prior auth` or `scanned`, and moves it to **`Filed Successfully`** (in the shared folder when one
   is set, otherwise inside the watched folder) as `EOB - LastName.pdf`,
   `Prior Auth - LastName.pdf` or `Document - LastName.pdf`. Doubts about amounts or authorization
   details never hold the upload back.
7. **Every EOB and every prior authorization gets a DrChrono task** assigned to the **Front Office**
   user group, linked to the patient and the document. The task says what was read from the PDF, what
   the app already did, and what to check. One task per patient.
   * **EOB**: when every amount column was identified and the payments add up to the check total, the app
     also creates the EOB record (payer, check/EFT number, date, total, the scanned EOB) and adds a
     billing note on each visit. When they do not, it writes neither and the task says why.
   * **Prior authorization**: the number, dates, visits/units, codes and status are in the task, in the
     document description, and on the **Prior Auths** tab with Copy buttons.
8. **A PDF that cannot be filed** raises a macOS notification and appears on the **Not Filed** tab with
   the reason. With a shared folder it is moved to **`Not Filed`** in that folder; without one it stays
   where it was saved. The app leaves it alone after that; **Try again** on that tab has it processed
   once more. This is what happens when the patient cannot be identified, the PDF cannot be read, a safe
   redacted copy cannot be made, or DrChrono refuses the upload. In a multi-patient PDF the patients
   that were identified are still filed, and the original goes to Not Filed for the rest.

### Settling a document by hand

The Chart Filer tabs (Not Filed, Prior Auths, Insurance Cards) show how many items are waiting as a white
number in a red circle on the tab's top right corner; the Chart Filer, Payments and To enter in DrChrono
buttons in the main window show the same circle beside their name. No circle means nothing is waiting.

A document the app could not place waits on the **Not Filed** tab. Beside Open PDF there are now:

* **Save to a Chart…**: search by last name, "last, first" or date of birth, pick the patient, and the
  document is filed there through the usual steps (label, task, fax). For a document naming several
  patients, each unplaced patient has its own line; every chart gets its own copy with the other patients'
  parts blacked out, as before. A document the app could not read any patient blocks from goes to one
  chart only: it cannot black out what it cannot locate.
* **Create a New Chart**: offered when the document gives the name, date of birth and sex of someone with no
  chart. **A chart is never made by itself.** Creating it files the document there, creates a task for the
  Front Office group to contact the patient, and emails the patient how to book when the document shows an
  email address that is clearly theirs (the email can be turned off in Settings > Chart Filer). Possible
  duplicates (same date of birth and a similar name, or the same name born within five years) are named
  in the line, so the existing chart can be picked instead.
* **New Patient…**: shown on a document when Create a New Chart is not, for a scan of a new patient that the
  app could not read the name, date of birth and sex from, whether or not it looks like a referral. Type the
  first and last name, the date of birth and the sex, and an email and a cell phone if you have them (the
  name and date of birth start from whatever was read). DrChrono is checked first: someone with that name
  and date of birth is shown with **File in This Chart** and no chart is made; possible duplicates are
  listed with **File in This Chart** beside each and **Create Anyway**. Creating the chart then does what
  Create a New Chart does: the PDF is filed in the new chart, the patient is emailed how to book when an
  email was entered, and the Front Office group gets a task to call the patient to schedule. Not offered for
  EOBs and prior authorizations.
* **Not a Clinical Document**: moves it to the Not Filed folder and takes it off the list.

A choice is carried out at once and is not remembered if the app is quit before it finishes. In test mode
no chart is made and nothing is filed outside the test patient.

### The fax folder (surgery centers)

A second folder. A PDF saved in it is **sent to the surgery center named in it, by fax or by email, and
filed in the chart as well**. The two do not depend on each other.

* **Surgery centers** are in Settings > Chart Filer, under "Surgery centers: fax or email": a name exactly
  as it is printed on the forms (for example `Barranca Surgery Center`), a **Fax / Email** switch, and
  the fax number or the email address. Add as many as you need; each center has its own choice.
* **Routing**: the **file name** decides. Put the surgery center in the name of the PDF you save here:
  the whole name (`Barranca Surgery Center Physician Forms.pdf`) or just the word that sets it apart
  (`Barranca forms.pdf`, `LaVeta packet.pdf`); case, spacing and punctuation do not matter. This is what
  makes a form work that prints one center in its heading and has another ticked. Only when the file name
  names no listed center is the PDF's text searched for the names (OCR for scans), and then exactly one
  center must be named in it.
* **Saved again**: a form that was filed but not sent can be renamed with the center and saved in the
  folder again. It is sent, and not filed a second time. A form is sent to the same place once only.
* **Fax**: the whole PDF is emailed to `1<number>@nextivafax.com`, from the "Send from" address, with the
  subject `Surgical Forms`, an empty body, and the PDF attached as `SurgicalForms.pdf` (Nextiva refuses
  attachment names with special characters).
* **Email**: the same PDF, with the same subject and attachment name, is sent straight to the center's
  address with a short text ("Please find the surgical forms attached.", editable in Settings). The
  subject, the text and the attachment name carry no patient details; keep it that way, and email only
  centers that have agreed to receive forms by email.
* **No center named in the file name or the PDF, more than one, or a number or address that is not valid**: nothing is sent, the PDF
  is still filed, a notification says "A PDF was not sent to the surgery center", and the Not Filed tab
  shows it as NOT SENT.
* **Never held as a batch**: forms saved in this folder are sent straight away, one at a time and ahead of
  anything else waiting, however many are saved together. (Before, three or more saved at once were held
  until the evening with other big uploads.)
* **Filing**: in the chart as `Surgical Forms`, tagged `surgical forms`.
* **Sending** uses Gmail with Google's own sign-in. The app asks for one Gmail permission, sending;
  it cannot read mail. It sends when Google is signed in as the "Send from" address, or as an account
  that has it as a verified "Send mail as" alias (tick the alias box in Settings > Sign-In). Nextiva accepts faxes
  only from the fax user's own (primary) email address; whether it accepts an alias is worth one test
  fax sent by hand from Gmail with From set to the alias.
* **"Sent" means the email was handed to Gmail.** Whether the fax went through is reported by Nextiva,
  by email to the sender, as it is when you fax by hand.
* **Test mode**: nothing reaches a surgery center, by fax or by email. Sending is only simulated, unless
  you enter a test fax number in Settings > Sign-In; then everything goes to that number instead.


### Google setup (once, also used by the letters)

1. In Google Cloud Console (signed in to your Workspace), create a project, enable the **Gmail API**, and
   set the OAuth consent screen to **Internal**.
2. Create an **OAuth client ID** of type **Desktop app**. Copy its client ID and client secret into
   Settings > Sign-In.
3. Click **Sign in to Google** and sign in as the "Send from" address.

### Two Macs

Each Mac watches **its own folder**, so a PDF only ever exists on one Mac and is filed once. To collect
the results in one place, choose the same **shared folder** in Settings > Chart Filer on both Macs: filed PDFs go to
`Filed Successfully` in it and unfiled ones to `Not Filed` in it.

* The **Not Filed** and **Prior Auths** lists, with their Copy buttons, appear only on the Mac whose
  folder picked the PDF up.
* Each Mac signs in to DrChrono (and Google) itself; sign-ins are never copied between Macs.
* As a safety net, every uploaded document carries a fingerprint tag (`cf` + letters and digits). If the
  very same PDF is saved on both Macs, the second one finds the tag in the chart and does not upload again.
* If the shared folder cannot be reached, filed PDFs stay with that Mac's own folders until it can.

### Insurance cards

A scan of an insurance card (page 1 = front, page 2 = back) is **never written by the app on its own**.

1. The app reads the company, member ID, group number, plan name, payer ID and the name on the card,
   looks for the patient, and moves the PDF to **`Insurance Cards - Waiting`** inside the watched folder.
   A macOS notification says a card is waiting. Nothing is in DrChrono yet.
2. On the **Insurance Cards** tab, check the patient (the DrChrono patient ID is filled in when the app
   found one; type it when it did not), correct any field, and choose **Primary, Secondary or Tertiary**.
3. **Show what is on file** tells you what that slot holds now (company and the last four characters of
   the ID) and whether saving would replace it or update it.
4. **Look up payer ID** searches DrChrono's payer list by the company name; click a result to use its ID.
5. **Save to DrChrono** uploads the scan to the chart's Documents (tag `insurance card`), writes the
   chosen insurance with the card pictures, reads it back to confirm, and moves the PDF to
   `Filed Successfully` as `Insurance Card - LastName.pdf`. **Discard** takes the card off the list
   and writes nothing.

Rules it follows:

* Same ID number as what is on file in that slot: the card's fields are laid over the existing record,
  so the subscriber details and plan type already there are kept.
* A different ID number: the slot is replaced with a new record holding only what is on the card, with
  "subscriber is the patient" set. If the patient is not the subscriber, finish that in DrChrono.
* In test mode, insurance can be saved only for the test patient.
* DrChrono's own warning applies: changing insurance information may make past appointments unbillable.
* Card text is small and often printed over a pattern, so OCR mistakes are likely. Read every field
  against the card before saving. A page that only looks like a card (some registration forms) may land
  on this tab; Discard it and file it by hand.

### What DrChrono's API does not allow (checked in its published reference)

| You asked for | What the API allows | What the app does |
|---|---|---|
| Post the EOB to billing for the visit | Insurance payments and adjustments on billing lines are read-only (`/api/transactions` is GET only) | Billing note on the visit plus a Front Office task; staff post the payment |
| Add the prior auth to the Authorizations section | `/api/patient_authorizations` is GET only | Files the letter and creates a Front Office task with the details to enter |
| Post to the EOB section | `POST /api/eobs` exists | Creates the EOB record |

Not yet tried against DrChrono from this app: creating an EOB record, adding a billing
note, finding the user group, creating a task, reading authorizations, writing insurance through the
patient record, and faxing. Try each on the test patient first, in test mode.

## Good to know

* The letters start in **test mode** too unless Referral Letters' settings were copied over: no letter goes
  to a real recipient. Turn it off in Settings > Letters.
* "Handed to Nextiva" means the email reached Gmail. Nextiva reports by email to the sender whether each
  fax went through.
* DrChrono's limit is 500 calls an hour, now shared by all three parts.
* **Where things are kept**: `~/Library/Application Support/DrChronoFrontDeskAssistant/`
  * `Copay/`: `history.json` (patient IDs, codes, dates, insurer names, amounts), `excluded.json`, `config.json`.
  * `Letters/`: `recipients.json`, `sent.json`, `config.json`, `fields.json`, `icd_cache.json`.
  * `ChartFiler/`: `config.json`, `store.json`, `activity.log`, and `Processing/` for PDFs being worked on.
  * `shared.json`: the settings every part uses (ports, doctor ID, fax sender).
  * Client secrets and sign-in tokens are in the Mac Keychain only. No patient names are written to these
    files, except the Prior Auths and Insurance Cards lists in `ChartFiler/store.json`, as in ChartFiler.
    Keep the Mac's disk encrypted (FileVault).

## What changed from the separate apps

* Referral Letters' own worklist is gone: the schedule is the list, and the date picker reaches earlier days.
  "No Letter Needed" is gone with it.
* A patient's referrers can be set before any letter is written, and are saved as soon as they are ticked.
* Copay Predictor used to ask DrChrono for read-only permissions. With one sign-in for everything, the app
  now holds the permissions chart filing needs. The estimates still only read.
* ChartFiler's tab for settings moved to the Settings window; its "Start" happens by itself.

## Source

* `Sources/DrChronoKit`: the one sign-in (token manager, Keychain) and the Gmail sender.
* `Sources/CopayCore`, `Sources/LetterCore`, `Sources/ChartFilerCore`: the rules of each part, as in the
  separate apps. `swift run LetterSelfTest`, `swift run FilerSelfTest` and `swift test` check them.
* `Sources/DrChronoFrontDeskAssistant`: the Mac app (the folder keeps its first name). `Documents/` is the visit documents. `Shared/` (app, sign-in, settings window, first-launch
  copy), `Copay/` (schedule and main window), `Letters/` (referrers, letter, fax), `Filer/` (folder watching,
  filing, Chart Filer window).

## Vision and eye pressure in the letter

The referrer letter and the After Visit Summary say, before the diagnoses: "The vision was … in the right eye
and … in the left eye. The intraocular pressures were …mmHg right eye and …mmHg left eye." The values are
visionOD, visionOS, iopOD and iopOS, read the same way as for the forms (Vital Flowsheet first). An eye with
no value is left out; a sentence with no values is not written. The names to look for are in
Settings > Documents.

Both also say what comes next, from the flowsheet entries nextVisit, nextDil, nextProcOD and nextProcOS. The
summary ends with "Your next appointment will be …. You will be dilated in … eye(s). You are tentatively
scheduled for … right eye, … left eye." The letter says "The patient's next appointment will be …. The
patient is tentatively scheduled for …" after the plan, with nothing about dilation. A blank entry is left
out, and so is a sentence with nothing to say. These four are found by name only.

## The operation on a surgery center's forms

A form field matched to "Surgery planned" (both eyes, right eye or left eye) is filled from the "Surgery OD"
and "Surgery OS" entries of the visit's plan. Only the operation is printed, followed by "right eye" or "left
eye": everything from the first mention of risks, benefits, alternatives or consent onward is left out. An
entry that says "to consider" or "would recommend observation" is ignored. Fields named Procedure, Consent or
Operation are matched by themselves when a form is added; for a form added earlier, choose the variable under
Fields in Settings > Documents. The box can still be typed in before the form goes out.

## License

RetinaOC Assistant is free software: you can redistribute it and/or modify it under the terms of the GNU
General Public License, version 3, as published by the Free Software Foundation. It is distributed in the
hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
or FITNESS FOR A PARTICULAR PURPOSE. See [LICENSE](LICENSE) for the full text.

## Copay assistance

A patient with DrChrono's "Copay Assistance" flag shows a red **Copay Assistance** badge beside their name.
For those patients the drug (any J or Q code) and the injection (67028) are left out of today's estimate: in the
expanded view the amounts are still shown next to the codes, greyed and marked "copay assistance". The prior
balance leaves out what is still owed on those codes from earlier visits too. Flags are
read from the patient's chart and re-read every half hour. Reading the flag names needs DrChrono's `settings`
permission, the same one the Vital Flowsheet needs.

Opening a visit's arrow shows **Prior balance** under the codes: each earlier visit and code the patient still
owes on, with the amount. For a flagged patient the drug and injection lines are greyed and marked "copay
assistance · left out"; the Prior balance column is the sum of the lines that are not greyed.

## The 401 on /api/users/current

DrChrono answers some addresses with a redirect (asking for the signed-in user is one), and the system
followed the redirect without the sign-in, which DrChrono then refused with 401. The sign-in is now kept on
a redirect that stays on DrChrono. Tasks also no longer ask who is signed in when they are going to a user
group, which is the usual case.

On an insurance card, the patient can be given by the chart ID shown on the chart in DrChrono (letters and
digits) as well as by DrChrono's own number for the patient. **Find Patient…** beside the box searches
DrChrono by last name, "last, first" or date of birth and fills the ID in.

## A refused request is not a lost sign-in

When DrChrono answers 401, the app renews its sign-in and sends the request once more. If that renewal fails,
the sign-in really is gone and the sign-in screen is shown. If the renewal works and the request is refused
again, it is that one request DrChrono will not take: the app stays signed in, the schedule stays on screen
with the error shown, and Chart Filer tries the file once more after two minutes and then moves it to Not
Filed, naming the request that was refused (for example "GET /api/eobs answered 401").

## When DrChrono refuses the sign-in

The message now carries DrChrono's own reason. `invalid_client`: the client ID and secret stored on this Mac
are not the ones on DrChrono's API page; enter both again. `invalid_grant` while signing in: the redirect
address in Settings does not match the one registered for the API application. `invalid_grant` at any other
time: the saved sign-in has expired or been withdrawn; sign in again. If the app says the ID and secret
could not be saved to the Keychain, quit and reopen it and choose Always Allow when macOS asks.

If the message is about DrChrono's call limit (the token address answered 429), nothing is wrong with the
sign-in: DrChrono has asked this Mac to wait. The app stops asking until the wait is over (ten minutes to an
hour), because asking again only lengthens it. Leave it alone, then sign in or carry on.

## Big uploads to Chart Filer

One or two PDFs are filed as soon as they arrive. More than that waiting at once is a batch, and so is a pile
left over when the app is opened: a batch is held and filed after hours (6 PM to 6 AM to start with), one PDF
at a time with a rest between them, so it cannot use up DrChrono's hourly call allowance during clinic. A PDF
that arrives by itself while a batch is held is still filed straight away. The Chart Filer window shows how
many are held and has a **File Held Now** button; the hours, the size of a batch and the rest are in
Settings > Chart Filer > Big uploads.

## A task for a PDF filed by hand

When you pick the chart for a PDF on the Not Filed tab (Save to a Chart), the sheet has a tick box, already
ticked, to create a DrChrono task for the Front Office group: "File, Process and Notate". The task is made
only once the PDF is in the patient's chart, and is linked to the patient and the document. The box starts
unticked for an insurance card. EOBs and prior authorizations keep their own task. The title and the group
are in Settings > Chart Filer.

## When DrChrono's call limit is reached

A 429 from DrChrono, to any part of the app, now stops every part of it from calling DrChrono until the wait
is over: the time DrChrono gave (never more than an hour), or a minute when it gave none. Calling again sooner is refused, counts against the allowance and keeps the Mac locked out.
Signing in with a different API application's client ID ends the wait, since it has its own allowance.

**Clear Queue** in the Chart Filer window takes every waiting PDF (the ordinary queue and the held batch) out
of the queue without calling DrChrono. Nothing is deleted: the PDFs move to the Not Filed folder and are
listed on the Not Filed tab, to be filed later with Try again or Save to a Chart.

## Which billing line a Square payment goes on

A payment posted on a visit is put, whole, on one billing line so DrChrono does not show it as unallocated:
the exam (99202-99215, 99241-99245, 92002, 92004, 92012, 92014). A visit with no exam on it takes the line
the patient owes most on, else its first line that is not a drug. If the visit has no billing codes yet, the
payment waits: it is listed under To verify as "Waiting for the visit's billing codes", checked again every
half hour, and posted once the codes are in. **Post Without a Code** posts it on the visit straight away
(unallocated). After a week without codes it is handed back to a person.

## Patient forms and physician forms for a surgery center

Each form added under a surgery center in Settings > Documents is marked **Patient form** or **Physician
form**. When a center has both, the Surgical Packet window shows a switch between the two sets; each is
filled with the patient's details and is its own PDF. Patient forms are printed or emailed as before.
For physician forms, Save to PDF keeps the boxes fillable (with whatever has been typed so far) so the file
can be finished later in Preview or Acrobat; the file is named SurgicalPacketPhysicianForms.pdf. A center
with forms of one kind only works as before.

## Staying inside DrChrono's call allowance

DrChrono allows each API application **500 calls an hour, counted from the top of each hour**, unless it has
agreed to more. Every call the app makes (the schedule, Chart Filer, letters, payments) goes through one gate
that counts them:

* The app uses at most 450 of the 500. The count is kept across restarts and starts again when the hour turns.
* Work nobody is waiting for (the schedule refreshing itself, the Square check, a held batch of PDFs) stops
  once 250 are spent, so the rest is there for what people do: opening a day, a letter, a form, filing a PDF.
* Calls are also spaced: the first ten after a quiet spell go straight through, a longer run goes at a
  hundred a minute.
* The Chart Filer window shows "DrChrono calls this hour: N of 450".
* The schedule reads each patient's chart (name and flags together) once a day, and each patient's billed
  codes once a day and again when one of their notes is locked; Refresh re-reads the codes at once.

If DrChrono raises the limit for your application (email api@drchrono.com with the application's name),
enter the new number in Settings > Sign-In. If DrChrono does answer 429, the app waits the time it gives
before any part calls again, and the Chart Filer log says whether it was the hourly limit or "too fast".

## Finding a patient who is not on today's schedule

The bar at the top of the main window searches DrChrono by last name, "last, first" or date of birth. Pick
the patient (one match is picked for you) and their last visit appears with the same buttons a schedule row
has: Referrer Letter, Referral Request, DMV Form, Work Excuse, Surgical Packet and the rest. The visit is
the latest one that took place on or before today; cancelled, no-show, rescheduled and future appointments
are left out. When there were several, a menu lets you pick an earlier one (up to eight). The app looks
back a year at a time, up to three years. The Referrer Letter needs a locked note, as on the schedule.
**Close** puts the bar away. Nothing is written to DrChrono by searching.
