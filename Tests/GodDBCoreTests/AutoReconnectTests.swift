import Foundation
import Testing
@testable import GodDBCore

/// 자동 재연결 판단(ErrorText.isConnectionLost)이 끊김 오류만 true 로 보는지.
@Suite("Auto reconnect")
struct AutoReconnectTests {
    @Test func notConnectedIsConnectionLost() {
        #expect(ErrorText.isConnectionLost(DBError.notConnected))
    }

    @Test func nonConnectionDBErrorsAreNotLost() {
        #expect(!ErrorText.isConnectionLost(DBError.readOnlyBlocked))
        #expect(!ErrorText.isConnectionLost(DBError.transactionOpen))
        #expect(!ErrorText.isConnectionLost(DBError.cancelled))
    }

    @Test func mssqlDropIsLostButAuthIsNot() {
        #expect(ErrorText.isConnectionLost(MSSQLError(number: 20017, message: "connection dropped")))
        #expect(!ErrorText.isConnectionLost(MSSQLError(number: 18456, message: "login failed")))
    }

    @Test func unrelatedErrorIsNotLost() {
        struct Boom: Error {}
        #expect(!ErrorText.isConnectionLost(Boom()))
    }
}
