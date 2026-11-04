import Foundation
import Testing
@testable import VaultCore

@Suite struct PasswordGeneratorTests {
    @Test func defaultsAre16CharsWithAllSets() throws {
        let options = GeneratorOptions()
        #expect(options.length == 16)
        for seed in 0..<200 {
            var rng = SeededRNG(state: UInt64(seed))
            let pw = try PasswordGenerator.generate(options, using: &rng)
            #expect(pw.count == 16)
            #expect(pw.contains(where: { $0.isLetter }))
            #expect(pw.contains(where: { $0.isNumber }))
            #expect(pw.contains(where: { GeneratorOptions.defaultSpecialAllowlist.contains($0) }))
        }
    }

    @Test(arguments: [4, 5, 16, 31, 32])
    func respectsLength(length: Int) throws {
        var options = GeneratorOptions()
        options.length = length
        #expect(try PasswordGenerator.generate(options).count == length)
    }

    @Test func lengthIsClampedTo4Through32() throws {
        var options = GeneratorOptions()
        options.length = 100
        #expect(try PasswordGenerator.generate(options).count == 32)
        options.length = 1
        #expect(try PasswordGenerator.generate(options).count == 4)
    }

    @Test func onlyAllowlistedSpecials() throws {
        var options = GeneratorOptions()
        options.letters = false
        options.digits = false
        options.specialAllowlist = "!#  !a1"  // duplicates, spaces, a letter and a digit are ignored
        #expect(PasswordGenerator.specialCharacters(from: options.specialAllowlist) == ["!", "#"])
        let pw = try PasswordGenerator.generate(options)
        #expect(pw.allSatisfy { $0 == "!" || $0 == "#" })
    }

    @Test func digitsOnly() throws {
        var options = GeneratorOptions()
        options.letters = false
        options.special = false
        options.length = 6
        #expect(try PasswordGenerator.generate(options).allSatisfy({ $0.isNumber }))
    }

    @Test func noSetsOrEmptyAllowlistIsAnError() {
        var options = GeneratorOptions()
        options.letters = false; options.digits = false; options.special = false
        #expect(throws: PasswordGeneratorError.noCharacterSets) { try PasswordGenerator.generate(options) }
        options.special = true
        options.specialAllowlist = "   "
        #expect(throws: PasswordGeneratorError.emptySpecialAllowlist) { try PasswordGenerator.generate(options) }
    }

    @Test func roughlyUniform() throws {
        var options = GeneratorOptions()
        options.letters = false; options.special = false
        options.length = 32
        var counts = [Character: Int]()
        var rng = SeededRNG(state: 42)
        for _ in 0..<2000 {
            for c in try PasswordGenerator.generate(options, using: &rng) { counts[c, default: 0] += 1 }
        }
        // 64,000 digits over 10 symbols: expect ~6,400 each.
        #expect(counts.count == 10)
        for (_, n) in counts { #expect(abs(n - 6400) < 400) }
    }

    @Test func entropyIsLengthTimesLog2Pool() {
        var options = GeneratorOptions()
        options.special = false
        // 62-symbol pool × 16 ≈ 95.3 bits
        #expect(abs(PasswordGenerator.entropyBits(for: options) - 16 * log2(62.0)) < 0.001)
    }

    @Test func strengthMeterRanksObviousCases() {
        #expect(PasswordStrength.estimate("") == .veryWeak)
        #expect(PasswordStrength.estimate("password") < .fair)
        #expect(PasswordStrength.estimate("aaaaaaaaaaaaaaaaaaaa") < .fair)
        #expect(PasswordStrength.estimate("correct horse battery staple") >= .good)
        #expect(PasswordStrength.estimate("Tr0ub4dor&3-xK9#mQ2z") == .strong)
    }
}
