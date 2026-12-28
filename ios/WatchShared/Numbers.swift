import Foundation

extension Double {
    /// "12,5" style numbers for the Italian UI.
    func it(_ digits: Int = 0) -> String {
        formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "it_IT")))
    }
}

extension Double {
    /// A load as people say it: "53", "42,5".
    var kg: String { it(abs(self - rounded()) < 0.05 ? 0 : 1) }
}

extension String {
    /// Reads "85,4" or "85.4".
    var italianDouble: Double? {
        Double(trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }
}
