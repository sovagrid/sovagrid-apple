// SPDX-License-Identifier: MIT
// SovaGrid — Copyright (C) 2026 Jigokuraku01

import XCTest

final class HubMfaUITests: XCTestCase {
    private let address = "__FIXTURE_ADDRESS__"

    override func setUp() { continueAfterFailure = false }

    func testNativeSecondFactorAndRecoveryCode() {
        let app = XCUIApplication(bundleIdentifier: "com.sovagrid.app")
        app.launch()
        app.buttons["Мониторинг"].tap()
        startLogin(app)
        let code = app.textFields["Код из приложения"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Выйти"].exists)
        XCTAssertFalse(app.secureTextFields["Пароль"].exists)
        code.tap()
        code.typeText("000000")
        app.buttons["Подтвердить"].tap()
        let error = app.alerts["Ошибка Hub"]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertTrue(error.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Проверьте код")).firstMatch.exists)
        error.buttons["ОК"].tap()
        code.tap()
        code.typeText("123456")
        app.buttons["Подтвердить"].tap()
        XCTAssertTrue(app.staticTexts["Fixture Hub server"].waitForExistence(timeout: 10))
        app.buttons["Выйти"].tap()

        startLogin(app)
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        app.buttons["hub-mfa-method"].tap()
        app.buttons["Резервный код"].tap()
        let recovery = app.secureTextFields["Резервный код"]
        XCTAssertTrue(recovery.waitForExistence(timeout: 5))
        recovery.tap()
        recovery.typeText(String(repeating: "a", count: 32))
        app.buttons["Подтвердить"].tap()
        XCTAssertTrue(app.staticTexts["Fixture Hub server"].waitForExistence(timeout: 10))
        app.buttons["Выйти"].tap()

        startLogin(app)
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        app.buttons["Вернуться к входу"].tap()
        XCTAssertTrue(app.secureTextFields["Пароль"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Подтвердить"].exists)
        XCTAssertFalse(app.buttons["Выйти"].exists)
        print("SOVAGRID_NATIVE_MFA_TOTP_RECOVERY_CANCEL_PASSED")
    }

    private func startLogin(_ app: XCUIApplication) {
        let addressField = app.textFields["https://hub.example.com"]
        XCTAssertTrue(addressField.waitForExistence(timeout: 10))
        if addressField.value as? String != address {
            addressField.tap()
            addressField.typeText(address)
        }
        let username = app.textFields["Логин"]
        if username.value as? String != "fixture-phone" {
            username.tap()
            username.typeText("fixture-phone")
        }
        let password = app.secureTextFields["Пароль"]
        password.tap()
        password.typeText("local-fixture-password")
        app.buttons["Войти"].tap()
    }
}
