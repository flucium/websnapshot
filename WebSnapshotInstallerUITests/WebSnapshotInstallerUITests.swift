import Foundation
import Testing
import XCUIAutomation

@MainActor
@Suite(.serialized)
struct WebSnapshotInstallerUITests {

    @Test func offersInstallationWhenWebSnapshotIsMissing() throws {
        let app = launchInstaller(scenario: "notInstalled")

        defer {
            app.terminate()
        }

        try requireScreen("WebSnapshot Installer", in: app)

        let update = app.buttons["Update"]

        try #require(update.exists)
        #expect(!update.isEnabled)

        try click(app.buttons["Install"])
        try requireScreen("Install WebSnapshot", in: app)
    }

    @Test func offersInstallationAndUpdateWhenWebSnapshotIsInstalled() throws {
        let app = launchInstaller(scenario: "installed")

        defer {
            app.terminate()
        }

        try requireScreen("WebSnapshot Installer", in: app)
        try click(app.buttons["Install"])
        try requireScreen("Install WebSnapshot", in: app)
        try click(app.buttons["Cancel"])
        try requireScreen("WebSnapshot Installer", in: app)
        try click(app.buttons["Update"])
        try requireScreen("Update WebSnapshot", in: app)
    }

    @Test func showsErrorAtLaunchWhenInstallationCheckFails() {
        let app = launchInstaller(scenario: "checkFailed")

        defer {
            app.terminate()
        }

        let message = app.staticTexts["WebSnapshot Installer does not have permission to access the file."]

        #expect(message.waitForExistence(timeout: 5))
        #expect(app.buttons["Try Again"].exists)
    }

    @Test func completesInstallerPreviewThroughAllSixStages() throws {
        let app = launchInstaller(scenario: "notInstalled")

        defer {
            app.terminate()
        }

        try click(app.buttons["Install"])
        try requireScreen("Install WebSnapshot", in: app)
        try continueTo("Review Documents", in: app)
        try continueTo("Choose an Installation Location", in: app)
        try continueTo("Confirm Installation", in: app)
        try requireVersion("2.2.1", identifier: "installer-confirmation-version", in: app)

        try click(app.buttons["Install"])
        try requireScreen("Installation in Progress", in: app)
        try requireScreen("Installation Preview Complete", in: app, timeout: 10)

        #expect(app.buttons["Done"].exists)
    }

    @Test func displaysAllThreeInstallerDocuments() throws {
        let app = launchInstaller(scenario: "notInstalled")

        defer {
            app.terminate()
        }

        try click(app.buttons["Install"])
        try continueTo("Review Documents", in: app)

        let documents = [
            ("Terms of Use", "TERMSOFUSE"),
            ("License", "LICENSE"),
            ("Third-Party Licenses", "LICENSE_THIRDPARTY")
        ]

        for (title, resourceName) in documents {
            let tab = app.descendants(matching: .any).matching(identifier: title).firstMatch

            try click(tab)

            let body = app.descendants(matching: .any).matching(identifier: "installer-document-" + resourceName).firstMatch

            try #require(body.waitForExistence(timeout: 5))

            let contents = [body.label, body.value as? String ?? ""]

            #expect(contents.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        }
    }

    @Test func defaultsToSystemApplicationsAndCanSwitchToUserApplications() throws {
        let app = launchInstaller(scenario: "notInstalled")

        defer {
            app.terminate()
        }

        try click(app.buttons["Install"])
        try continueTo("Review Documents", in: app)
        try continueTo("Choose an Installation Location", in: app)

        let systemLocation = app.descendants(matching: .any).matching(identifier: "/Applications").firstMatch

        let userLocation = app.descendants(matching: .any).matching(identifier: "~/Applications").firstMatch

        try #require(systemLocation.exists)
        try #require(userLocation.exists)
        try continueTo("Confirm Installation", in: app)

        let confirmation = app.staticTexts["installer-confirmation-location"]

        try #require(confirmation.waitForExistence(timeout: 5))
        #expect(confirmation.label == "/Applications" || (confirmation.value as? String) == "/Applications")

        try click(app.buttons["Back"])
        try requireScreen("Choose an Installation Location", in: app)
        try click(userLocation)
        try continueTo("Confirm Installation", in: app)

        try #require(confirmation.waitForExistence(timeout: 5))
        #expect(confirmation.label == "~/Applications" || (confirmation.value as? String) == "~/Applications")
    }

    @Test func changesInstallerConfirmationVersionWhenSwitchingReleaseType() throws {
        let app = launchInstaller(scenario: "notInstalled")

        defer {
            app.terminate()
        }

        try click(app.buttons["Install"])
        try continueTo("Review Documents", in: app)
        try continueTo("Choose an Installation Location", in: app)
        try continueTo("Confirm Installation", in: app)
        try requireVersion("2.2.1", identifier: "installer-confirmation-version", in: app)

        try click(app.buttons["Back"])
        try requireScreen("Choose an Installation Location", in: app)
        try selectRelease("Prerelease", in: app)
        try continueTo("Confirm Installation", in: app)
        try requireVersion("2.3.0", identifier: "installer-confirmation-version", in: app)

        try click(app.buttons["Back"])
        try requireScreen("Choose an Installation Location", in: app)
        try selectRelease("Stable", in: app)
        try continueTo("Confirm Installation", in: app)
        try requireVersion("2.2.1", identifier: "installer-confirmation-version", in: app)
    }

    @Test func defaultsToStableWhenUpdaterOpens() throws {
        let app = launchInstaller(scenario: "installed")

        defer {
            app.terminate()
        }

        try click(app.buttons["Update"])
        try requireScreen("Update WebSnapshot", in: app)
        try requireVersion("2.2.1", identifier: "updater-installed-version", in: app)
        try requireVersion("2.2.1", identifier: "updater-latest-release-version", in: app)

        #expect(app.staticTexts["WebSnapshot is up to date for this release type."].exists)
    }

    @Test func changesLatestReleaseWhenSwitchingReleaseType() throws {
        let app = launchInstaller(scenario: "installed")

        defer {
            app.terminate()
        }

        try click(app.buttons["Update"])
        try requireVersion("2.2.1", identifier: "updater-latest-release-version", in: app)
        try selectRelease("Prerelease", in: app)
        try requireVersion("2.3.0", identifier: "updater-latest-release-version", in: app)
        try requireVersion("2.2.1", identifier: "updater-installed-version", in: app)

        try selectRelease("Stable", in: app)
        try requireVersion("2.2.1", identifier: "updater-latest-release-version", in: app)
    }

    @Test func completesUpdatePreviewOnlyWhenAnUpdateIsAvailable() throws {
        let app = launchInstaller(scenario: "installed")

        defer {
            app.terminate()
        }

        try click(app.buttons["Update"])
        try requireVersion("2.2.1", identifier: "updater-latest-release-version", in: app)

        #expect(!app.buttons["Continue"].exists)

        try selectRelease("Prerelease", in: app)
        try requireVersion("2.3.0", identifier: "updater-latest-release-version", in: app)
        try continueTo("Confirm Update", in: app)
        try requireVersion("2.3.0", identifier: "updater-confirmation-version", in: app)

        try click(app.buttons["Update"])
        try requireScreen("Update in Progress", in: app)
        try requireScreen("Update Preview Complete", in: app, timeout: 10)
        try requireVersion("2.3.0", identifier: "updater-preview-version", in: app)

        #expect(app.buttons["Done"].exists)
    }

    private func selectRelease(_ title: String, in app: XCUIApplication) throws {
        let option = app.descendants(matching: .any).matching(identifier: title).firstMatch

        try click(option)
    }

    private func requireVersion(_ version: String, identifier: String, in app: XCUIApplication) throws {
        let expectedVersion = NSPredicate(format: "label == %@ OR value == %@", version, version)

        let versionText = app.staticTexts.matching(identifier: identifier).matching(expectedVersion).firstMatch

        try #require(versionText.waitForExistence(timeout: 5))
    }

    private func requireScreen(_ title: String, in app: XCUIApplication, timeout: TimeInterval = 5) throws {
        try #require(app.staticTexts[title].waitForExistence(timeout: timeout))
    }

    private func continueTo(_ title: String, in app: XCUIApplication) throws {
        try click(app.buttons["Continue"])

        try requireScreen(title, in: app)
    }

    private func click(_ element: XCUIElement) throws {
        try #require(element.waitForExistence(timeout: 5))

        element.click()
    }

    private func launchInstaller(scenario: String) -> XCUIApplication {
        let app = XCUIApplication()

        app.launchEnvironment["WEBSNAPSHOT_INSTALLER_UI_TEST_SCENARIO"] = scenario

        app.launch()

        return app
    }
}
