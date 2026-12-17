//
//  ConfirmingToggleView.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import ConfigurableKit
import UIKit

/// A settings switch that asks before it turns off. `confirmTurningOff`
/// is handed a decision: `true` keeps the switch off and stores it, `false`
/// puts it back on and changes nothing. Turning it on is stored at once.
final class ConfirmingToggleView: ConfigurableToggleView {
    typealias Decision = @MainActor (_ confirmed: Bool) -> Void

    var confirmTurningOff: (@MainActor (_ decide: @escaping Decision) -> Void)?

    override func valueChanged() {
        guard !switchView.isOn, let confirmTurningOff else {
            super.valueChanged()
            return
        }
        confirmTurningOff { [weak self] confirmed in
            self?.finishTurningOff(confirmed: confirmed)
        }
    }

    private func finishTurningOff(confirmed: Bool) {
        if confirmed {
            boolValue = false
        } else {
            switchView.setOn(true, animated: true)
        }
    }
}

/// `.toggle`, with a question before the switch turns off.
nonisolated struct ConfirmingToggleAnnotation: ConfigurableObject.AnnotationProtocol {
    let confirmTurningOff: @MainActor (_ decide: @escaping ConfirmingToggleView.Decision) -> Void

    @MainActor
    func createView(fromObject object: ConfigurableObject) -> ConfigurableView {
        let view = ConfirmingToggleView(storage: object.valueStorage)
        view.confirmTurningOff = confirmTurningOff
        return view
    }
}
