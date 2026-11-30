# DrChrono Front Desk Assistant (Mac)

One app in place of three: **Copay Predictor**, **Referral Letters** and **ChartFiler**.

* The main window is the day's schedule with each patient's estimate (Copay Predictor).
* Every visit has a **Fax Letter** button. It becomes active once the visit's note is locked in DrChrono.
* The arrow beside a visit opens the **codes** behind the estimate and the patient's **referrers**, with
  **Add Referrer…** to add a contact there.
* The chart filing part (ChartFiler) works in the background. Its window opens by itself when a PDF is
  put in the watched folder, and otherwise stays out of the way.

**Status: not yet built on a Mac.** There is no Mac where this was written. What was checked:

| Part | How it was checked |
|---|---|
| Estimating rules and history file reader | Compiled with Swift 5.10 on Linux; 20 unit tests pass |
| Letter wording, recipients, NPI parsing, fax address, sent log | Compiled on Linux; `LetterSelfTest` passes (117 checks) |
| Document reading rules (EOBs, prior authorizations, cards, surgery-center matching) | Compiled on Linux; `FilerSelfTest` passes (95 checks) |
| The shared sign-in, the three DrChrono clients, Gmail client | Compiled on Linux; never run against the real services |
| App logic (schedule, letters, referrers, folder watching, first-launch copy of the old apps' files) | Type-checked on Linux against stand-ins for the Mac-only pieces; the first-launch copy was run against a made-up folder |
| Screens | Type-checked on Linux against a loose stand-in for SwiftUI, which checks that they use the app's own code correctly but not Apple's exact rules |
| PDF layout and OCR, Keychain, sign-in callback, notifications, menu bar item | Syntax-checked only |

So the first `./build_app.sh` may stop on errors in the screens. Send the error text back and they get fixed.

## Build (on the Mac)

```
xcode-select --install        # once, if Apple's developer tools are not installed
./build_app.sh
```

The script runs the self-tests, then builds `build/DrChronoFrontDeskAssistant.app`. Move it to Applications.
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
* No scope is requested, so DrChrono offers every scope the API application has. The app reads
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
* **Fax Letter** is greyed out until the note is locked. Auto-refresh reloads today's schedule every five
  minutes, so the button wakes up by itself; a notification (no patient name) says when a note was locked.
  Clicking it opens the letter: recipients, the text (editable), **Preview**, and **Fax**.
  **Nothing is faxed without a click on Fax and a confirmation that lists the recipients.**
  After a letter has gone the button reads **Faxed**; if Gmail did not answer it reads **Check Sent**.
* The **arrow** opens:
  * **Codes**: each code with copay, deductible, coinsurance and what the estimate rests on. The **x** leaves
    a code out of the estimate; the reload arrow puts it back.
  * **Referrers**: the people this patient's letters go to. Ticked ones get the letter and stay ticked for
    the next visit. The chart's referring doctor and primary care physician are offered, not ticked.
    **Add Referrer…** adds one from the address book, the public **NPI lookup**, or typed in. A new contact's
    card opens with Copy buttons, because DrChrono's API cannot add to its Contacts list.
    **To enter in DrChrono** appears in the toolbar while new contacts still have to be typed into DrChrono.
* The toolbar also has the date, the **History** menu (upload or download the past claims the estimates
  rest on), auto-refresh and Settings.

## Chart filing

* Choose the watched folder in Settings > Chart Filer. Watching starts by itself whenever the app is open
  and signed in. Closing the windows leaves the app in the menu bar, still watching.
* When a PDF is saved into the folder, the **Chart Filer** window opens: Activity, Not Filed, Prior Auths
  and Insurance Cards, as in ChartFiler. A **Chart Filer** button also appears in the main window's toolbar
  while something is waiting for a person. The window is always reachable from the Window menu and the
  menu bar item.
* It starts in **test mode** unless ChartFiler's settings were copied over: it writes to DrChrono only for
  the test patient and shows what it would do for everyone else.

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
* `Sources/DrChronoFrontDeskAssistant`: the Mac app. `Shared/` (app, sign-in, settings window, first-launch
  copy), `Copay/` (schedule and main window), `Letters/` (referrers, letter, fax), `Filer/` (folder watching,
  filing, Chart Filer window).
