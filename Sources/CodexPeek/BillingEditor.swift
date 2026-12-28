import AppKit

/// A modal editor deliberately keeps billing data out of the pasteboard and logs.
@MainActor
enum BillingEditor {
    struct AccountChanged: Error {}

    static func present(details: BillingDetails?, email: String, save: (BillingDetails?) throws -> Void) {
        let alert = NSAlert()
        alert.messageText = "Update billing details"
        alert.informativeText = "Copy the balance from API Platform billing. This Mac saves a manual reading for the current account. Refreshing quota won’t change it."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if details != nil { alert.addButton(withTitle: "Clear saved details…") }

        func field(_ value: String, _ placeholder: String, _ label: String) -> NSTextField {
            let input = NSTextField(string: value)
            input.placeholderString = placeholder
            input.setAccessibilityLabel(label)
            input.widthAnchor.constraint(equalToConstant: 322).isActive = true
            input.maximumNumberOfLines = 1
            input.cell?.isScrollable = true
            return input
        }
        let amount = field(details.map { NSDecimalNumber(decimal: $0.apiCreditBalanceUSD).stringValue } ?? "",
                           "0.00", "API credit balance in US dollars")
        let organization = field(details?.organization ?? "", "Personal", "Organization label")
        let renewal = field(BillingDetails.dateText(details?.renewalDate), "YYYY-MM-DD", "Next renewal date, optional")
        let fields = NSStackView(views: [
            NSTextField(labelWithString: "API credit balance (USD)"), amount,
            NSTextField(labelWithString: "Organization label"), organization,
            NSTextField(labelWithString: "Next ChatGPT renewal (optional)"), renewal
        ])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 6
        fields.setFrameSize(fields.fittingSize)
        alert.accessoryView = fields
        alert.window.initialFirstResponder = amount
        amount.nextKeyView = organization
        organization.nextKeyView = renewal
        NSApp.activate(ignoringOtherApps: true)

        while true {
            let result = alert.runModal()
            do {
                if result == .alertThirdButtonReturn {
                    let prompt = NSAlert()
                    prompt.messageText = "Clear saved billing details?"
                    prompt.informativeText = "Only the local balance and renewal date for this account will be removed."
                    prompt.addButton(withTitle: "Cancel")
                    prompt.addButton(withTitle: "Clear")
                    guard prompt.runModal() == .alertSecondButtonReturn else { continue }
                    try save(nil)
                    return
                }
                guard result == .alertFirstButtonReturn else { return }
                let dateText = renewal.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = organization.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let balance = BillingDetails.parseBalance(amount.stringValue) else {
                    alert.informativeText = "Enter a non-negative balance in dollars with up to two decimal places, such as 25.50."
                    alert.window.initialFirstResponder = amount
                    continue
                }
                guard BillingDetails.isValidOrganization(label) else {
                    alert.informativeText = "Enter an organization label of 1 to 120 characters. A nickname works."
                    alert.window.initialFirstResponder = organization
                    continue
                }
                let date = BillingDetails.parseDate(dateText)
                guard dateText.isEmpty || date != nil else {
                    alert.informativeText = "Use a valid date in YYYY-MM-DD format or leave the date blank."
                    alert.window.initialFirstResponder = renewal
                    continue
                }
                try save(BillingDetails(accountEmail: email, organization: label,
                                        apiCreditBalanceUSD: balance, renewalDate: date, checkedAt: Date()))
                return
            } catch is AccountChanged {
                let warning = NSAlert()
                warning.messageText = "The active account changed"
                warning.informativeText = "Your changes weren’t saved. Check the active account and try again."
                warning.runModal()
                return
            } catch {
                alert.informativeText = "Couldn’t update the local reading. Check the permissions on the Billing folder in Application Support."
            }
        }
    }
}
