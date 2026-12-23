import Foundation

/// What the Claude program puts into every request besides Lintel's own text, and Lintel cannot switch off. One
/// sentence for every consent that leads to Claude (notes, dictation). Measured with
/// `scripts/provider-canary/request.py`; change it only after that run says the request changed.
public enum ClaudeProgramDisclosure {
    public static var text: LocalizedStringResource {
        LocalizedStringResource(
            "Added by the Claude program, and it can’t be turned off: your Claude account’s email and ID, installation and session IDs, its version, your system and processor. Versions older than 2.1.353 also add the system version, your shell, the date and the path of an empty temporary folder.",
            comment: "Claude consent: what the Claude program adds to a request by itself")
    }
}
