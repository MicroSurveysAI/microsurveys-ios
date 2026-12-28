//
//  ThumbsView.swift
//  MicroSurveysSDK
//
//  THUMBS question view: a thumbs-up / thumbs-down pair. Selecting one fills it
//  with the accent color. Submits `{ "value": "up" | "down" }`.
//

#if canImport(UIKit)
import UIKit

public final class ThumbsView: QuestionBaseView {

    private enum Side { case up, down }
    private var selected: Side?

    private lazy var upButton = makeButton(emoji: "👍", label: theme.labels.thumbsUp)
    private lazy var downButton = makeButton(emoji: "👎", label: theme.labels.thumbsDown)

    public override func setUp() {
        upButton.addTarget(self, action: #selector(upTapped), for: .touchUpInside)
        downButton.addTarget(self, action: #selector(downTapped), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [upButton, downButton])
        row.axis = .horizontal
        // `.fill` (not `.center`) so both buttons share the exact same height regardless of the
        // emoji glyphs' intrinsic metrics; `.fillEqually` keeps their widths equal too.
        row.alignment = .fill
        row.distribution = .fillEqually
        row.spacing = 16
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        // Fill the full available width (two equal halves) instead of a small centered pair.
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            upButton.heightAnchor.constraint(equalToConstant: theme.controlHeight),
            downButton.heightAnchor.constraint(equalToConstant: theme.controlHeight)
        ])
        refresh()
    }

    private func makeButton(emoji: String, label: String) -> UIButton {
        let b = UIButton(type: .system)
        // Native emoji reads better than the SF Symbol hand glyphs.
        b.setTitle(emoji, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 32)
        b.accessibilityLabel = label
        b.layer.cornerRadius = theme.controlCornerRadius
        b.layer.cornerCurve = .continuous
        b.layer.borderWidth = 1
        return b
    }

    @objc private func upTapped() { selected = .up; refresh(); notifyChanged() }
    @objc private func downTapped() { selected = .down; refresh(); notifyChanged() }

    private func refresh() {
        style(upButton, on: selected == .up)
        style(downButton, on: selected == .down)
    }

    private func style(_ button: UIButton, on: Bool) {
        button.backgroundColor = on ? theme.accent : theme.surface
        button.tintColor = on ? theme.accentText : theme.text
        button.layer.borderColor = (on ? theme.accent : theme.border).cgColor
    }

    public override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        refresh()
    }

    public override var currentAnswer: SurveyAnswerValue? {
        switch selected {
        case .up:   return .thumb(.up)
        case .down: return .thumb(.down)
        case .none: return nil
        }
    }
}
#endif
