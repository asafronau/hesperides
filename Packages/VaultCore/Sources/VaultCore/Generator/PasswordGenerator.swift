import Foundation

public enum PasswordGeneratorError: Error, Equatable, Sendable {
    case noCharacterSets
    case emptySpecialAllowlist
}

/// Character-based password generator (DESIGN.md §7).
public enum PasswordGenerator {
    public static let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    public static let digits = Array("0123456789")

    /// Special characters from the allowlist: de-duplicated, without whitespace, letters or digits.
    public static func specialCharacters(from allowlist: String) -> [Character] {
        var seen = Set<Character>()
        return allowlist.filter { c in
            !c.isWhitespace && !c.isLetter && !c.isNumber && seen.insert(c).inserted
        }
    }

    /// The enabled, non-empty character sets.
    public static func characterSets(for options: GeneratorOptions) throws(PasswordGeneratorError) -> [[Character]] {
        var sets: [[Character]] = []
        if options.letters { sets.append(letters) }
        if options.digits { sets.append(digits) }
        if options.special {
            let special = specialCharacters(from: options.specialAllowlist)
            guard !special.isEmpty else { throw .emptySpecialAllowlist }
            sets.append(special)
        }
        guard !sets.isEmpty else { throw .noCharacterSets }
        return sets
    }

    public static func generate(_ options: GeneratorOptions) throws(PasswordGeneratorError) -> String {
        var rng = SystemRandomNumberGenerator()  // cryptographically secure on Apple platforms
        return try generate(options, using: &rng)
    }

    /// Picks uniformly (no modulo bias) and, when the length allows, includes at least one
    /// character from every enabled set.
    public static func generate(_ options: GeneratorOptions, using rng: inout some RandomNumberGenerator) throws(PasswordGeneratorError) -> String {
        let sets = try characterSets(for: options)
        let length = options.length.clamped(to: GeneratorOptions.lengthRange)
        let pool = sets.flatMap { $0 }

        var chars: [Character] = []
        chars.reserveCapacity(length)
        if length >= sets.count {
            for set in sets { chars.append(set[Int.random(in: 0..<set.count, using: &rng)]) }
        }
        while chars.count < length {
            chars.append(pool[Int.random(in: 0..<pool.count, using: &rng)])
        }
        chars.shuffle(using: &rng)
        return String(chars)
    }

    /// Approximate entropy of a generated password: length × log2(pool size).
    public static func entropyBits(for options: GeneratorOptions) -> Double {
        guard let sets = try? characterSets(for: options) else { return 0 }
        let pool = sets.reduce(0) { $0 + $1.count }
        return Double(options.length.clamped(to: GeneratorOptions.lengthRange)) * log2(Double(pool))
    }
}

/// Rough strength estimate for any password (used for the master password meter).
public enum PasswordStrength: Int, Comparable, Sendable, CaseIterable {
    case veryWeak, weak, fair, good, strong

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public static func estimateBits(_ password: String) -> Double {
        guard !password.isEmpty else { return 0 }
        var pool = 0
        if password.contains(where: { $0.isLowercase }) { pool += 26 }
        if password.contains(where: { $0.isUppercase }) { pool += 26 }
        if password.contains(where: { $0.isNumber }) { pool += 10 }
        if password.contains(where: { $0.isASCII && !$0.isLetter && !$0.isNumber }) { pool += 33 }
        if password.contains(where: { !$0.isASCII }) { pool += 100 }
        // Repeated characters add little; count distinct characters at full value, repeats at a quarter.
        let distinct = Set(password).count
        let effectiveLength = Double(distinct) + Double(password.count - distinct) * 0.25
        return effectiveLength * log2(Double(max(pool, 2)))
    }

    public static func estimate(_ password: String) -> PasswordStrength {
        switch estimateBits(password) {
        case ..<28: .veryWeak
        case ..<45: .weak
        case ..<60: .fair
        case ..<80: .good
        default: .strong
        }
    }

    public var label: String {
        switch self {
        case .veryWeak: "Very weak"
        case .weak: "Weak"
        case .fair: "Fair"
        case .good: "Good"
        case .strong: "Strong"
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
