import UIKit

extension UIResponder {
    private static weak var found: UIResponder?

    /// Who has the keys.
    static var first: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.noveletteIsFirst), to: nil, from: nil, for: nil)
        return found
    }

    @objc private func noveletteIsFirst() { UIResponder.found = self }
}
