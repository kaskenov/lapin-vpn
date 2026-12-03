import Testing
@testable import lapin

struct PAMLineTests {
    @Test func enablesUncommentedPamTid() {
        #expect(pamLineEnablesTouchID("auth       sufficient     pam_tid.so"))
    }

    @Test func ignoresCommentedPamTid() {
        #expect(!pamLineEnablesTouchID("#auth       sufficient     pam_tid.so"))
    }

    @Test func ignoresUnrelatedAuthLine() {
        #expect(!pamLineEnablesTouchID("auth       required       pam_opendirectory.so"))
    }
}

struct DoctorExecutableTests {
    @Test func missingToolIsFailure() {
        let line = doctorCheckExecutable(at: "/no/such/path/openconnect", name: "openconnect")
        #expect(line.isFailure)
    }

    @Test func systemShellIsOk() {
        let line = doctorCheckExecutable(at: "/bin/sh", name: "sh")
        #expect(!line.isFailure)
    }
}