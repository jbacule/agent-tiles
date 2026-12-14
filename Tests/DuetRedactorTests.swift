import Testing
@testable import Agent_Tiles_Dev

struct DuetRedactorTests {
    @Test func removesEmailsTokensAndKeys() {
        let text = """
        Mailed jane.doe@example.com. Used Bearer abcdefghijklmnop1234 and sk-ant-api03-abcdefghijklmnopqrstuvwx,
        ghp_abcdefghijklmnopqrstuvwxyz0123456789, AKIAIOSFODNN7EXAMPLE and
        eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U
        """
        let out = DuetRedactor.redact(text)
        for secret in ["jane.doe@example.com", "abcdefghijklmnop1234", "sk-ant-api03", "ghp_", "AKIAIOSFODNN7EXAMPLE", "eyJhbGci"] {
            #expect(!out.text.contains(secret), "\(secret) leaked")
        }
        #expect(out.count >= 6)
    }

    @Test func removesMRNsAndPhones() {
        let out = DuetRedactor.redact("Patient MRN 004417352, call (555) 123-4567 or 555-987-6543. SSN 123-45-6789.")
        #expect(!out.text.contains("004417352"))
        #expect(!out.text.contains("123-4567"))
        #expect(!out.text.contains("987-6543"))
        #expect(!out.text.contains("123-45-6789"))
    }

    @Test func keepsOrdinaryText() {
        let text = "Fixed the login redirect in Sources/Auth.swift; 12 tests pass on iOS 18.2, PR #42."
        let out = DuetRedactor.redact(text)
        #expect(out.text == text)
        #expect(out.count == 0)
    }

    @Test func secretAssignments() {
        let out = DuetRedactor.redact("DATABASE_PASSWORD=hunter2hunter2 and api_key: 'zzzzzzzz'")
        #expect(!out.text.contains("hunter2"))
        #expect(!out.text.contains("zzzzzzzz"))
    }

    @Test func summaryModeDropsCode() {
        let out = DuetRedactor.redact("Changed it.\n```\nlet patient = \"Ana\"\n```\nDone.", dropCode: true)
        #expect(!out.text.contains("Ana"))
        #expect(out.text.contains("[code removed]"))
    }

    @Test func strictModeRemovesMore() {
        let text = "Visit 2024-03-01, order 123456, https://app.example.com/p?id=99"
        #expect(DuetRedactor.redact(text).text.contains("123456"))
        let strict = DuetRedactor.redact(text, strict: true).text
        #expect(!strict.contains("123456"))
        #expect(!strict.contains("2024-03-01"))
        #expect(!strict.contains("id=99"))
    }

    @Test func findsTheLastSummaryBlock() {
        let reply = "Work…\n<duet-summary>old</duet-summary>\nMore.\n<duet-summary>\nChanged A. Tests pass.\n</duet-summary>"
        #expect(DuetRedactor.summaryBlock(in: reply) == "Changed A. Tests pass.")
        #expect(DuetRedactor.summaryBlock(in: "No block here") == nil)
        #expect(DuetRedactor.summaryBlock(in: "<duet-summary>unclosed text") == "unclosed text")
    }
}
