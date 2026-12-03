//
//  ESMachListener.swift
//  ESExtension
//
//  Created by Doe Phương on 29/12/25.
//

import Foundation
import os

extension ESManager: NSXPCListenerDelegate {
    func setupMachListener() {
        xpcConnectionLock.withLock {
            if listener != nil {
                return
            }

            let listen = NSXPCListener(
                machServiceName: "endpoint-security.com.TranPhuong319.AppLocker.ESExtension.xpc"
            )
            listen.delegate = self
            listen.resume()
            listener = listen
            Logfile.esXPC.info(
                """
                [ESMachListener] MachService XPC listener resumed: \
                endpoint-security.com.TranPhuong319.AppLocker.ESExtension.xpc
                """
            )
        }
    }

    private func validateIncomingConnection(_ connection: NSXPCConnection) -> Bool {
        #if DEBUG
        return CodeSignatureValidator.validateXPCConnection(
            connection,
            requirement: connectionRequirementOverride ?? CodeSignatureValidator.mainAppRequirement
        )
        #else
        return CodeSignatureValidator.validateXPCConnection(connection)
        #endif
    }

    func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {

        Logfile.esXPC.debug(
            """
            [ESMachListener] Incoming XPC connection attempt \
            (pid=\(newConnection.processIdentifier, privacy: .public))
            """
        )

        guard validateIncomingConnection(newConnection) else {
            Logfile.esXPC.error(
                """
                [ESMachListener] Rejecting connection: Client signature verification failed \
                (pid=\(newConnection.processIdentifier, privacy: .public))
                """
            )
            return false
        }

        newConnection.exportedInterface =
            NSXPCInterface(with: ESAppProtocol.self)
        newConnection.exportedObject = self

        newConnection.remoteObjectInterface =
            NSXPCInterface(with: ESXPCProtocol.self)

        newConnection.invalidationHandler = { [weak self, weak newConnection] in
            guard let self, let conn = newConnection else { return }
            self.handleConnectionInvalidation(conn)
        }

        newConnection.interruptionHandler = {
            Logfile.esXPC.warning("[ESMachListener] Incoming XPC connection interrupted")
        }

        storeIncomingConnection(newConnection)
        newConnection.resume()

        Logfile.esXPC.debug("[ESMachListener] Accepted new XPC connection from client")
        return true
    }

    private func handleConnectionInvalidation(_ conn: NSXPCConnection) {
        Logfile.esXPC.debug("[ESMachListener] Incoming XPC connection invalidated")
        removeIncomingConnection(conn)

        let processID = conn.processIdentifier
        let hasRemainingConnForPID = xpcConnectionLock.withLock {
            activeConnections.contains { $0.connection.processIdentifier == processID }
        }
        guard !hasRemainingConnForPID else {
            Logfile.esXPC.debug(
                """
                [ESMachListener] Another active XPC connection exists for PID \(processID, privacy: .public); \
                keeping authenticated state.
                """
            )
            return
        }

        // Clear main app PID if this was the last active connection for the main app
        let (wasMainApp, disconnectedUIDs) = processIDLock.withLock { () -> (Bool, [uid_t]) in
            let clearedUIDKeys = authenticatedMainAppsByUID.filter { $0.value.pid == pid_t(processID) }.map(\.key)
            for key in clearedUIDKeys {
                authenticatedMainAppsByUID.removeValue(forKey: key)
            }
            if let mainPID = authenticatedMainAppPID, pid_t(processID) == mainPID {
                authenticatedMainAppPID = nil
                authenticatedMainAppPIDVersion = nil
                Logfile.esXPC.debug(
                    "[ESMachListener] Cleared authenticated main app PID on connection invalidation"
                )
                return (true, clearedUIDKeys)
            }
            return (!clearedUIDKeys.isEmpty, clearedUIDKeys)
        }

        if wasMainApp {
            if disconnectedUIDs.isEmpty {
                handleMainAppDisconnect(forUID: nil)
            } else {
                for uid in disconnectedUIDs {
                    handleMainAppDisconnect(forUID: uid)
                }
            }
        }
    }
}
