import ChartFilerCore
import SwiftUI

/// Settings for chart filing (the Chart Filer tab of the Settings window).
struct FilerSettingsTab: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var model: FilerModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox("Folder") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(model.cfg.watchFolder.isEmpty ? "No folder chosen" : model.cfg.watchFolder)
                                .textSelection(.enabled)
                            Spacer()
                            Button("Choose...") { model.chooseFolder() }.disabled(model.watching)
                        }
                        Text("This Mac's own folder. Every PDF saved here is filed in the patient's chart. The Chart Filer window stays closed until a PDF arrives.")
                            .font(.caption).foregroundColor(.secondary)
                        HStack {
                            if model.watching {
                                Button("Stop Watching") { model.stop() }
                            } else {
                                Button("Start Watching") { model.start() }
                                    .disabled(model.cfg.watchFolder.isEmpty || !session.signedIn)
                            }
                            Text(model.status).font(.caption).foregroundColor(.secondary)
                        }
                        Text("Folders can be changed while watching is stopped.")
                            .font(.caption).foregroundColor(.secondary)
                        Divider()
                        HStack {
                            Text("Shared folder:")
                            Text(model.cfg.sharedFolder.isEmpty ? "none" : model.cfg.sharedFolder).textSelection(.enabled)
                            Spacer()
                            if !model.cfg.sharedFolder.isEmpty {
                                Button("Clear") { model.cfg.sharedFolder = "" }.disabled(model.watching)
                            }
                            Button("Choose...") { model.chooseSharedFolder() }.disabled(model.watching)
                        }
                        Text("Optional, for two Macs: choose the same shared folder on both. Filed PDFs go to \"Filed Successfully\" in it and PDFs that could not be filed go to \"Not Filed\" in it. Without one, filed PDFs go to \"Filed Successfully\" inside the folder above and unfiled PDFs stay where they were saved.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .padding(6)
                }

                GroupBox("Fax folder (surgery centers)") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(model.cfg.faxFolder.isEmpty ? "No fax folder chosen" : model.cfg.faxFolder)
                                .textSelection(.enabled)
                            Spacer()
                            if !model.cfg.faxFolder.isEmpty {
                                Button("Clear") { model.cfg.faxFolder = "" }.disabled(model.watching)
                            }
                            Button("Choose...") { model.chooseFaxFolder() }.disabled(model.watching)
                        }
                        Text("A PDF saved here is sent to the surgery center whose name is printed in it, and filed in the chart as well. If no listed center (or more than one) is named, it is filed but not sent, and you are told.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .padding(6)
                }

                GroupBox("Surgery centers: fax or email") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Choose for each place how its forms are sent. Other places forms go to, such as a low vision clinic, can be listed here too.")
                            .font(.caption).foregroundColor(.secondary)
                        ForEach($model.cfg.faxRecipients) { $r in
                            HStack {
                                TextField("Name as printed on the forms", text: $r.name)
                                Picker("Send by", selection: $r.delivery) {
                                    Text("Fax").tag(FaxRecipient.Delivery.fax)
                                    Text("Email").tag(FaxRecipient.Delivery.email)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 120)
                                if r.delivery == .email {
                                    TextField("Email address", text: $r.email).frame(width: 230)
                                    Text(FaxRouter.emailAddress(r.email) == nil ? "not a valid address" : "")
                                        .font(.caption).foregroundColor(.orange).frame(width: 140, alignment: .leading)
                                } else {
                                    TextField("Fax number", text: $r.fax).frame(width: 150)
                                    Text(FaxRouter.address(fax: r.fax, domain: model.cfg.faxDomain) ?? "not a 10-digit number")
                                        .font(.caption).foregroundColor(.secondary).frame(width: 220, alignment: .leading)
                                }
                                TextField("Filed as (optional)", text: $r.fileAs).frame(width: 140)
                                    .help("What the form is called in the chart, for example Low Vision Referral. Blank = the email subject below.")
                                Button("Remove") { model.cfg.faxRecipients.removeAll { $0.id == r.id } }
                            }
                        }
                        Button("Add a surgery center") { model.cfg.faxRecipients.append(FaxRecipient()) }
                        HStack {
                            Text("Email subject")
                            TextField("subject", text: $model.cfg.faxSubject).frame(width: 220)
                        }
                        HStack {
                            Text("Text of an email to a center")
                            TextField("Please find the surgical forms attached.", text: $model.cfg.emailBody)
                        }
                        Text("Fax: the PDF is emailed to Nextiva, which faxes it to the number. Email: the PDF is sent as an attachment (SurgicalForms.pdf) straight to the center's address, with the text above. Keep patient details out of the subject and the text, and email only centers that have agreed to receive forms that way. Both are sent from \(model.cfg.faxFrom) through the Google account on the Sign-In tab. In test mode everything goes to the test fax number there instead, or is only simulated when it is blank.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .padding(6)
                }

                GroupBox("Big uploads") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Hold several PDFs arriving together and file them after hours", isOn: $model.cfg.holdBatches)
                        Text("A single PDF is filed straight away. A pile of them, or a pile left over when the app is opened, would use up DrChrono's hourly call allowance and lock every Mac out for hours. Held files are filed one at a time in the evening, with a rest between them. The Chart Filer window has a button to file them sooner.")
                            .font(.caption).foregroundColor(.secondary)
                        Stepper("Hold when more than \(model.cfg.batchOver) are waiting at once", value: $model.cfg.batchOver, in: 1...20)
                            .disabled(!model.cfg.holdBatches)
                        Stepper("File held PDFs from \(model.cfg.batchFrom):00", value: $model.cfg.batchFrom, in: 0...23)
                            .disabled(!model.cfg.holdBatches)
                        Stepper("until \(model.cfg.batchUntil):00 the next morning", value: $model.cfg.batchUntil, in: 0...23)
                            .disabled(!model.cfg.holdBatches)
                        Stepper("Rest \(model.cfg.batchGap) seconds between held PDFs", value: $model.cfg.batchGap, in: 5...600, step: 5)
                            .disabled(!model.cfg.holdBatches)
                    }
                    .padding(6)
                }

                GroupBox("New patients") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Offer to make a chart when a document names a patient who is not in DrChrono", isOn: $model.cfg.createNewPatients)
                        Text("A chart is never made by itself. When a document gives the name, the date of birth and the sex of someone who has no chart, it waits on the Not Filed tab with two choices: Create a New Chart, or Save to a Chart to pick the existing one. Creating the chart files the document in it and makes a task for \(model.cfg.taskGroupName) to contact the patient. When the document does not give all three, New Patient… on the Not Filed tab lets you type them, with an email and a cell phone if you have them; DrChrono is checked for the same person first. EOBs and prior authorizations are never offered a new chart.")
                            .font(.caption).foregroundColor(.secondary)
                        Toggle("Email the new patient how to book", isOn: $model.cfg.emailNewPatients)
                            .disabled(!model.cfg.createNewPatients)
                        HStack { Text("Subject"); TextField("Subject", text: $model.cfg.newPatientSubject) }
                        HStack { Text("Text"); TextField("Text", text: $model.cfg.newPatientBody) }
                        Text("Sent when you create the chart, and only when the document shows an email address that is clearly the patient's. Keep the patient's name out of the subject and the text.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .padding(6)
                }

                GroupBox("Safety") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Test mode: write to DrChrono only for the test patient, and simulate everything else", isOn: $model.cfg.testMode)
                        HStack {
                            Text("Test patient's DrChrono ID")
                            TextField("ID", value: $model.cfg.testPatientID, format: IntegerFormatStyle<Int>().grouping(.never))
                                .frame(width: 140)
                        }
                        Toggle("Create a DrChrono task for every EOB and prior authorization that is filed", isOn: $model.cfg.createTasks)
                        HStack {
                            Text("Assign the tasks to the DrChrono user group")
                            TextField("Front Office", text: $model.cfg.taskGroupName).frame(width: 200)
                        }
                        HStack {
                            Text("Task for a PDF filed by hand from Not Filed")
                            TextField("File, Process and Notate", text: $model.cfg.manualTaskTitle).frame(width: 260)
                        }
                        Text("Offered, already ticked, when you choose Save to a Chart on the Not Filed tab. It is made only once the PDF is in the patient's chart, and not for insurance cards unless you tick it.")
                            .font(.caption).foregroundColor(.secondary)
                        Toggle("Open RetinaOC Assistant when I log in to this Mac", isOn: Binding(
                            get: { model.launchAtLogin },
                            set: { model.setLaunchAtLogin($0) }))
                        Text("The folder is watched only while the app is open. Closing its windows leaves it running in the menu bar.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .padding(6)
                }
            }
            .padding(8)
        }
        .onChange(of: model.cfg) { _ in model.saveConfig() }
    }
}
