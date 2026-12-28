//
//  SurveyViewController.swift
//  MicroSurveysSDK
//
//  The bottom-sheet card that hosts a survey: a header (progress + close), the
//  current question view, and a primary Next/Submit button. Handles multi-step
//  navigation, required-answer validation, theming, and reporting the result.
//
//  Presentation:
//   • iOS 15+ uses `UISheetPresentationController` (system bottom sheet, grabber,
//     dimming, interactive dismiss).
//   • iOS 14 falls back to a custom bottom card pinned over a dimmed backdrop.
//

#if canImport(UIKit)
import UIKit

public final class SurveyViewController: UIViewController, UIAdaptivePresentationControllerDelegate {

    // MARK: Inputs

    private let survey: Survey
    private let questions: [Question]
    private let theme: SurveyTheme
    private let completion: ((SurveyResult) -> Void)?

    // MARK: State

    private var index = 0
    private var answers: [String: SurveyAnswerValue] = [:]
    private var reported = false
    private var currentQuestionView: QuestionBaseView?

    /// Whether we present inside a system sheet (iOS 15+) vs the custom card.
    private var usesSystemSheet: Bool {
        guard theme.position == .bottom else { return false } // center → custom centered card
        if #available(iOS 15.0, *) { return true }
        return false
    }

    /// Whether the respondent may close/dismiss without answering (survey-level; default true).
    private var canDismiss: Bool { survey.dismissible ?? true }

    // MARK: Views

    private let dimView = UIView()
    private let card = UIView()
    private let progressLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let promptLabel = UILabel()
    private let scrollView = UIScrollView()
    private let questionContainer = UIView()
    private let primaryButton = UIButton(type: .system)

    private var cardBottomConstraint: NSLayoutConstraint?

    // Captured for the self-sizing sheet detent (iOS 16+): the scrolling content + its metrics.
    private let contentStack = UIStackView()
    private var pad: CGFloat = 0
    private var topInset: CGFloat = 0
    private var hasProgress = false
    /// The thank-you's auto-close, cancelled when the survey closes some other way first.
    private var thankYouTimer: DispatchWorkItem?
    /// The thank-you content, once shown; the sheet's detent grows to fit it.
    private var thankYouStack: UIStackView?
    /// Set once the survey starts closing, so it never closes twice (timer vs tap vs scrim).
    private var isClosing = false

    // MARK: Init

    /// Lays `root` and everything in it out in the shown language's direction: right to left for
    /// Arabic and Hebrew, left to right otherwise, whatever the device's own language. Run on every
    /// view added after the first layout too (each question, the thank-you). When the shown language
    /// isn't known (a survey without languages) nothing is changed: the card follows the app.
    private func applyLayoutDirection(to root: UIView) {
        guard theme.labels.forcesDirection else { return }
        let attribute: UISemanticContentAttribute = theme.labels.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        func walk(_ v: UIView) {
            v.semanticContentAttribute = attribute
            // "Natural" text follows the app's writing direction, not the view's: pin it to the card's.
            if let label = v as? UILabel, label.textAlignment == .natural { label.textAlignment = resolvedAlignment(.natural) }
            if let text = v as? UITextView, text.textAlignment == .natural { text.textAlignment = resolvedAlignment(.natural) }
            if let field = v as? UITextField, field.textAlignment == .natural { field.textAlignment = resolvedAlignment(.natural) }
            v.subviews.forEach(walk)
        }
        walk(root)
    }

    /// `.natural` as the card's leading side (left, or right for Arabic and Hebrew); others unchanged,
    /// and `.natural` too when the card follows the app's direction.
    private func resolvedAlignment(_ alignment: NSTextAlignment) -> NSTextAlignment {
        guard alignment == .natural, theme.labels.forcesDirection else { return alignment }
        return theme.labels.isRightToLeft ? .right : .left
    }

    public init(survey: Survey,
                theme: SurveyTheme = .default,
                completion: ((SurveyResult) -> Void)? = nil) {
        self.survey = survey
        self.questions = survey.orderedQuestions
        self.theme = theme
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = theme.interfaceStyle
        configurePresentation()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configurePresentation() {
        if usesSystemSheet {
            modalPresentationStyle = .pageSheet
            if #available(iOS 16.0, *), let sheet = sheetPresentationController {
                // Self-sizing: one custom detent that fits the content height (no medium/large, so
                // no empty space — the sheet is exactly as tall as the survey needs).
                let fit = UISheetPresentationController.Detent.custom(identifier: .init("msContent")) { [weak self] context in
                    guard let self else { return context.maximumDetentValue }
                    // UIKit adds the bottom safe-area inset on top of a custom detent's value, but our
                    // measurement already includes it (the button sits above the home indicator) — so
                    // take it back out. On iOS 26 floating sheets have no bottom inset, so this never
                    // showed; on iOS 27 the double-counted ~34pt ended up as empty space in the sheet.
                    let h = self.measuredContentHeight() - self.baseBottomInset
                    // Guard against a non-finite / non-positive measurement (possible if the resolver
                    // runs mid-transition): a NaN or <= 0 detent value crashes UIKit.
                    guard h.isFinite, h > 0 else { return context.maximumDetentValue }
                    return min(h, context.maximumDetentValue)
                }
                sheet.detents = [fit]
                sheet.prefersGrabberVisible = true
                if !theme.useNativeSheetCorners { sheet.preferredCornerRadius = theme.cornerRadius }
            } else if #available(iOS 15.0, *), let sheet = sheetPresentationController {
                // iOS 15 has no custom detents — fall back to the system medium/large.
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
                if !theme.useNativeSheetCorners { sheet.preferredCornerRadius = theme.cornerRadius }
            }
        } else {
            modalPresentationStyle = .overFullScreen
            modalTransitionStyle = .crossDissolve
        }
        presentationController?.delegate = self
        // Required (non-dismissible) surveys can't be swiped/pulled away.
        isModalInPresentation = !canDismiss
    }

    /// The sheet's own bottom safe-area inset (home indicator), excluding the keyboard-avoidance
    /// inset we add via `additionalSafeAreaInsets`.
    private var baseBottomInset: CGFloat {
        max(0, view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom)
    }

    /// The natural height the sheet should take to fit the survey content (chrome + scrollable
    /// content + button + safe-area insets). Used by the self-sizing custom detent on iOS 16+.
    @available(iOS 16.0, *)
    private func measuredContentHeight() -> CGFloat {
        let width = view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width
        let contentWidth = max(1, width - pad * 2)
        // Wrapping rows (NPS 0–10, emoji) can't know their height until they know their width, and
        // this can run before the first layout pass — so hand them the width they'll be laid out at.
        contentStack.setFlowLayoutWidth(contentWidth)
        let contentHeight = contentStack.systemLayoutSizeFitting(
            CGSize(width: contentWidth, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        // Use the BASE safe-area insets (excluding the keyboard-avoidance insets we add ourselves),
        // so an auto-focused open-text field doesn't inflate the detent via safeAreaInsets and then
        // leave surplus height in the sheet.
        let baseTopInset = max(0, view.safeAreaInsets.top - additionalSafeAreaInsets.top)
        // Header height: the compact progress line (its own line height + spacing) when multi-question,
        // otherwise nothing — matches the layout where content starts just below the progress line.
        let top = topInset + (hasProgress ? theme.captionFont.lineHeight + theme.spacing : 0) + baseTopInset
        // Gap below the button is max(pad, safeAreaBottom): on home-indicator devices the inset
        // already provides the breathing room, so we don't add `pad` on top of it. Clamp the inset
        // so the keyboard (which inflates safeAreaInsets.bottom for a focused field) can't balloon
        // the detent and jump the sheet to full height.
        let bottom = theme.spacing + theme.controlHeight + max(pad, min(baseBottomInset, 44))
        let questionHeight = top + contentHeight + bottom
        // During the thank-you, keep the sheet at least as tall as it was, and taller if the
        // message needs it (padding above and below, plus the home-indicator inset).
        if let thanks = thankYouStack {
            let rows = thanks.arrangedSubviews.map {
                $0.sizeThatFits(CGSize(width: contentWidth, height: .greatestFiniteMagnitude)).height
            }
            let thanksHeight = rows.reduce(0, +) + thanks.spacing * CGFloat(max(0, rows.count - 1))
            return max(questionHeight, baseTopInset + pad + thanksHeight + max(pad, min(baseBottomInset, 44)))
        }
        return questionHeight
    }

    // MARK: Lifecycle

    public override func viewDidLoad() {
        super.viewDidLoad()
        // Ensure the swipe-to-dismiss callback reaches us (the presentation
        // controller may not have existed yet at init time).
        presentationController?.delegate = self
        buildHierarchy()
        applyLayoutDirection(to: view)
        observeKeyboard()
        guard !questions.isEmpty else {
            // Nothing to show — report an immediately-completed empty result.
            report(completed: true, dismissed: false)
            return
        }
        showQuestion(at: 0, animated: false)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The custom card presents without a system transition and runs its own entrance in
        // viewDidAppear — pre-hide so there's no one-frame flash of the final state.
        if !usesSystemSheet {
            dimView.alpha = 0
            if theme.position == .center { card.alpha = 0 }
        }
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !usesSystemSheet { animateCardIn() }
        currentQuestionView?.activate()
    }

    // MARK: Hierarchy

    private func buildHierarchy() {
        if usesSystemSheet {
            view.backgroundColor = theme.surface
        } else {
            view.backgroundColor = .clear
            // Dim backdrop with tap-to-dismiss.
            // Scrim at a fixed ~40% (like a system sheet's dim), regardless of the configured
            // overlay color's own alpha — the dashboard sends an opaque hex.
            dimView.backgroundColor = theme.background.withAlphaComponent(0.4)
            dimView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(dimView)
            NSLayoutConstraint.activate([
                dimView.topAnchor.constraint(equalTo: view.topAnchor),
                dimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                dimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                dimView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            if canDismiss {
                dimView.addGestureRecognizer(
                    UITapGestureRecognizer(target: self, action: #selector(closeTapped)))
            }
        }

        // Card container.
        card.backgroundColor = theme.surface
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        if usesSystemSheet {
            NSLayoutConstraint.activate([
                card.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                card.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                card.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                // Extend the card to the physical bottom (its surface fills under the home indicator);
                // the button is padded above the safe area separately, so the bottom gap is
                // max(pad, safeAreaBottom) rather than pad + safeAreaBottom.
                card.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
        } else {
            card.layer.cornerRadius = theme.cornerRadius
            card.layer.cornerCurve = .continuous
            card.layer.shadowColor = theme.shadowColor.cgColor
            card.layer.shadowOpacity = theme.shadowOpacity
            card.layer.shadowRadius = theme.shadowRadius
            card.layer.shadowOffset = theme.shadowOffset

            if theme.position == .center {
                // Centered modal card: all corners rounded, inset from edges, vertically centered.
                card.layer.maskedCorners = [
                    .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner,
                ]
                // Center within the SAFE AREA (not the whole view) so that when the keyboard opens —
                // which raises the safe-area bottom — the dialog recenters in the reduced space above
                // the keyboard and keeps its natural size, instead of staying screen-centered and
                // compressing its content behind the keyboard.
                NSLayoutConstraint.activate([
                    card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                    card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                    card.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
                    card.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
                    card.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
                ])
            } else {
                // Bottom card (iOS 14 fallback): rounded top corners, pinned to the bottom.
                card.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                let bottom = card.bottomAnchor.constraint(equalTo: view.bottomAnchor)
                cardBottomConstraint = bottom
                NSLayoutConstraint.activate([
                    card.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    card.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    card.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
                    bottom,
                ])
            }
        }

        buildCardContents()
    }

    private func buildCardContents() {
        pad = theme.spacing + 4
        // Extra breathing room at the very top so the title/close button clear the sheet grabber.
        // Extra top breathing room only for the system sheet (it has the drag grabber up top).
        // Dialogs / custom cards have no grabber, so they use the normal padding.
        topInset = usesSystemSheet ? pad + 12 : pad

        // Header: progress label + close button.
        progressLabel.font = theme.captionFont
        progressLabel.adjustsFontForContentSizeCategory = true
        progressLabel.textColor = theme.secondaryText
        progressLabel.translatesAutoresizingMaskIntoConstraints = false

        // Close button: real Liquid Glass on iOS 26+ (UIButton.Configuration.glass — the native
        // material), and the classic gray "xmark.circle.fill" symbol on earlier versions. `.close`
        // type only draws chrome inside system bars, so we don't use it here.
        if #available(iOS 26.0, *) {
            var cfg = UIButton.Configuration.glass()
            cfg.image = UIImage(systemName: "xmark",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
            cfg.cornerStyle = .capsule
            cfg.baseForegroundColor = .secondaryLabel
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 13, bottom: 13, trailing: 13)
            closeButton.configuration = cfg
        } else {
            closeButton.setImage(
                UIImage(systemName: "xmark.circle.fill",
                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)),
                for: .normal)
            closeButton.tintColor = .secondaryLabel
        }
        closeButton.accessibilityLabel = theme.labels.close
        closeButton.isHidden = !canDismiss
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.setContentHuggingPriority(.required, for: .vertical)

        // Prompt (per-question question text).
        promptLabel.font = theme.promptFont
        promptLabel.adjustsFontForContentSizeCategory = true
        promptLabel.textColor = theme.text
        promptLabel.numberOfLines = 0
        promptLabel.textAlignment = resolvedAlignment(theme.alignment)
        promptLabel.translatesAutoresizingMaskIntoConstraints = false

        questionContainer.translatesAutoresizingMaskIntoConstraints = false

        // Wrap the prompt so we can inset only ITS right edge to clear the close button (the answer
        // controls below stay full width). The prompt now starts alongside the compact progress line
        // rather than below the full close-button height, so it needs the inset whenever the close
        // button is shown — for multi-question surveys too.
        let promptContainer = UIView()
        promptContainer.translatesAutoresizingMaskIntoConstraints = false
        promptContainer.addSubview(promptLabel)
        let promptRightInset: CGFloat = canDismiss ? 48 : 0
        NSLayoutConstraint.activate([
            promptLabel.topAnchor.constraint(equalTo: promptContainer.topAnchor),
            promptLabel.bottomAnchor.constraint(equalTo: promptContainer.bottomAnchor),
            promptLabel.leadingAnchor.constraint(equalTo: promptContainer.leadingAnchor),
            promptLabel.trailingAnchor.constraint(equalTo: promptContainer.trailingAnchor, constant: -promptRightInset),
        ])

        // Scrollable middle (prompt + question) so tall surveys / large text fit.
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.showsVerticalScrollIndicator = false
        contentStack.addArrangedSubview(promptContainer)
        contentStack.addArrangedSubview(questionContainer)
        contentStack.axis = .vertical
        contentStack.spacing = theme.spacing + 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        // Primary button.
        primaryButton.titleLabel?.font = theme.buttonFont
        primaryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        primaryButton.setTitleColor(theme.accentText, for: .normal)
        primaryButton.backgroundColor = theme.accent
        primaryButton.layer.cornerRadius = theme.controlCornerRadius
        primaryButton.layer.cornerCurve = .continuous
        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)

        card.addSubview(progressLabel)
        card.addSubview(closeButton)
        card.addSubview(scrollView)
        card.addSubview(primaryButton)
        // Single-question layout lets content start at the top, overlapping the close-button corner —
        // keep the button above the scroll view so it stays tappable (and fully visible).
        card.bringSubviewToFront(closeButton)

        // The "1 of N" progress only exists for multi-question surveys. For a single question there
        // is no header text, so start the content at the very top (no empty band above the prompt);
        // the close-button corner is cleared by the prompt's own right inset (above), while the
        // answer controls stay full width.
        // Start the content just below the compact progress LINE (its own line height), not below the
        // full 44pt close-button — the close button lives in the top-right corner and the prompt's
        // right inset clears it. This keeps the "N of M" counter from reserving a tall header band.
        hasProgress = questions.count > 1
        let scrollTop = hasProgress
            ? scrollView.topAnchor.constraint(equalTo: progressLabel.bottomAnchor, constant: theme.spacing)
            : scrollView.topAnchor.constraint(equalTo: card.topAnchor, constant: topInset)
        let contentTrailing = contentStack.trailingAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -pad)

        // Keep the button flush under the content. `<=` prevents it overrunning the card, while the
        // lower-priority `==` keeps it at the bottom edge when the sheet is sized exactly. If the
        // self-sizing detent overshoots slightly (e.g. the open-text field's soft min height), the
        // scroll view hugs its content (below) and the `==` yields — so any surplus falls *below*
        // the button instead of opening a gap between the content and the button.
        let buttonBottomMax = primaryButton.bottomAnchor.constraint(
            lessThanOrEqualTo: card.bottomAnchor, constant: -pad)
        // Never let the button run under the home indicator / safe area (or the keyboard, which
        // raises the safe-area bottom). Combined with buttonBottomMax, the bottom gap becomes
        // max(pad, safeAreaBottom) — so home-indicator devices don't get pad *plus* the inset.
        let buttonBottomSafe = primaryButton.bottomAnchor.constraint(
            lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor)
        let buttonBottomPin = primaryButton.bottomAnchor.constraint(
            equalTo: card.bottomAnchor, constant: -pad)
        buttonBottomPin.priority = UILayoutPriority(700) // below `hug` (740); see there

        NSLayoutConstraint.activate([
            // Header.
            closeButton.topAnchor.constraint(equalTo: card.topAnchor, constant: pad),
            closeButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -pad),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            progressLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: topInset),
            progressLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: pad),

            // Scrollable content (top anchor computed above).
            scrollTop,
            scrollView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: card.trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor,
                                                  constant: pad),
            contentTrailing,

            // Primary button pinned at the bottom.
            primaryButton.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: theme.spacing),
            primaryButton.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: pad),
            primaryButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -pad),
            buttonBottomMax,
            buttonBottomSafe,
            buttonBottomPin,
            primaryButton.heightAnchor.constraint(equalToConstant: theme.controlHeight)
        ])

        // Make the scroll view hug its content so the button always sits directly beneath the
        // content — no empty band in between — regardless of the resolved sheet/card height. Applies
        // to both the system sheet and the custom card. The priority must sit BELOW the content's
        // compression resistance (750): when the content is taller than the available space, this
        // yields and the content scrolls. At 999 it beat compression resistance instead, so a short
        // sheet crushed the content (NPS end labels drawn over the chips, second row cut off). It
        // stays above `buttonBottomPin` (700) so a tall sheet still keeps the button under the content.
        let hug = scrollView.contentLayoutGuide.heightAnchor
            .constraint(equalTo: scrollView.heightAnchor)
        hug.priority = UILayoutPriority(740)
        hug.isActive = true
    }

    /// Sets the prompt text, applying line-height + letter-spacing via attributes when they differ
    /// from the defaults (otherwise plain text, so Dynamic Type and wrapping behave normally).
    private func setPromptText(_ text: String) {
        if theme.promptLineHeightMultiple == 1 && theme.promptLetterSpacing == 0 {
            promptLabel.attributedText = nil
            promptLabel.text = text
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = theme.promptLineHeightMultiple
        paragraph.alignment = resolvedAlignment(theme.alignment)
        if theme.labels.forcesDirection {
            paragraph.baseWritingDirection = theme.labels.isRightToLeft ? .rightToLeft : .leftToRight
        }
        promptLabel.attributedText = NSAttributedString(string: text, attributes: [
            .font: theme.promptFont,
            .foregroundColor: theme.text,
            .paragraphStyle: paragraph,
            .kern: theme.promptLetterSpacing,
        ])
    }

    // MARK: Navigation

    private func showQuestion(at newIndex: Int, animated: Bool) {
        index = newIndex
        let question = questions[index]

        // Build the question view.
        let questionView = QuestionViewFactory.make(for: question, theme: theme)
        questionView.onAnswerChanged = { [weak self] in self?.updatePrimaryState() }

        // Swap into the container (with an optional crossfade).
        let outgoing = currentQuestionView
        currentQuestionView = questionView
        questionContainer.addSubview(questionView)
        NSLayoutConstraint.activate([
            questionView.topAnchor.constraint(equalTo: questionContainer.topAnchor),
            questionView.leadingAnchor.constraint(equalTo: questionContainer.leadingAnchor),
            questionView.trailingAnchor.constraint(equalTo: questionContainer.trailingAnchor),
            questionView.bottomAnchor.constraint(equalTo: questionContainer.bottomAnchor)
        ])

        // Update chrome.
        setPromptText(question.prompt)
        progressLabel.text = questions.count > 1 ? theme.labels.progress(index + 1, of: questions.count) : nil
        let isLast = index == questions.count - 1
        primaryButton.setTitle(isLast ? theme.labels.submit : theme.labels.next, for: .normal)
        applyLayoutDirection(to: questionView)
        updatePrimaryState()

        if animated {
            questionView.alpha = 0
            UIView.animate(withDuration: 0.22, animations: {
                questionView.alpha = 1
                outgoing?.alpha = 0
            }, completion: { [weak self] _ in
                outgoing?.removeFromSuperview()
                self?.currentQuestionView?.activate()
                // Re-fit the sheet only AFTER the outgoing view is removed — so the detent is measured
                // with a single question view in the container (two fully-pinned views over-constrain
                // the height) and after an open-text step's keyboard has settled. Invalidating detents
                // mid-transition / mid-keyboard-dismiss is what crashed the sheet.
                self?.refitSheet()
            })
        } else {
            outgoing?.removeFromSuperview()
            refitSheet()
        }
    }

    /// Re-resolve the self-sizing sheet detent for the current content (iOS 16+ system sheet only).
    private func refitSheet() {
        if #available(iOS 16.0, *), usesSystemSheet {
            sheetPresentationController?.animateChanges { [weak self] in
                self?.sheetPresentationController?.invalidateDetents()
            }
        }
    }

    private func updatePrimaryState() {
        let valid = currentQuestionView?.isAnswerValid ?? false
        primaryButton.isEnabled = valid
        primaryButton.alpha = valid ? 1 : 0.45
    }

    @objc private func primaryTapped() {
        guard let questionView = currentQuestionView else { return }
        guard questionView.isAnswerValid else { return }

        // Record this question's answer (if any).
        let question = questions[index]
        if let value = questionView.currentAnswer {
            answers[question.id] = value
        }

        if index < questions.count - 1 {
            view.endEditing(true)
            showQuestion(at: index + 1, animated: true)
        } else {
            report(completed: true, dismissed: false)
            showThankYouThenDismiss()
        }
    }

    @objc private func closeTapped() {
        report(completed: false, dismissed: true)
        dismissSelf()
    }

    // MARK: Result

    private func report(completed: Bool, dismissed: Bool) {
        guard !reported else { return }
        reported = true
        let ordered = questions.compactMap { q -> SurveyAnswer? in
            guard let value = answers[q.id] else { return nil }
            return SurveyAnswer(questionId: q.id, value: value)
        }
        completion?(SurveyResult(surveyId: survey.id,
                                 answers: ordered,
                                 completed: completed,
                                 dismissed: dismissed))
    }

    /// Brief "thanks" confirmation after a completed submission, then auto-dismiss. The response was
    /// already recorded by `report(...)`; this is purely the closing acknowledgement.
    private func showThankYouThenDismiss() {
        view.endEditing(true)
        closeButton.isHidden = true
        scrollView.isHidden = true
        primaryButton.isHidden = true
        progressLabel.isHidden = true

        let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 48, weight: .semibold)))
        check.tintColor = theme.accent
        check.contentMode = .scaleAspectFit

        let label = UILabel()
        let message = ThankYouTiming.message(survey.successMessage, defaultMessage: theme.labels.thanks)
        label.text = message
        label.font = theme.promptFont
        label.textColor = theme.text
        label.textAlignment = .center
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.required, for: .vertical)

        let stack = UIStackView(arrangedSubviews: [check, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = theme.spacing
        stack.alpha = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        // VoiceOver reads the message as one element; double-tapping it closes, like a tap.
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = message
        stack.accessibilityTraits = .button
        card.addSubview(stack)
        applyLayoutDirection(to: stack)
        thankYouStack = stack
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            // Full width, so a long message wraps across the card instead of in a narrow column.
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: pad),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -pad),
            stack.topAnchor.constraint(greaterThanOrEqualTo: card.topAnchor, constant: pad),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -pad),
        ])
        // Place the message before anything animates. Its first layout would otherwise run inside
        // the sheet resize (or the keyboard closing) below, which slides it in from the card's
        // top-left corner instead of fading it in where it belongs.
        UIView.performWithoutAnimation { card.layoutIfNeeded() }

        // A long message can need more room than the last question did: grow the sheet to fit it.
        if usesSystemSheet, #available(iOS 16.0, *), let sheet = sheetPresentationController {
            sheet.animateChanges { sheet.invalidateDetents() }
        }

        // Tapping the thank-you closes it at once.
        card.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(thankYouTapped)))

        UIView.animate(withDuration: 0.25) { stack.alpha = 1 }
        UIAccessibility.post(notification: .layoutChanged, argument: stack)

        var delayMs = ThankYouTiming.durationMs(message: survey.successMessage, pace: survey.successPace,
                                                defaultMessage: theme.labels.thanks)
        // Screen-reader users need longer: VoiceOver has to reach and read the message first.
        if UIAccessibility.isVoiceOverRunning { delayMs *= 2 }
        let timer = DispatchWorkItem { [weak self] in self?.dismissSelf() }
        thankYouTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: timer)
    }

    @objc private func thankYouTapped() {
        dismissSelf()
    }

    private func dismissSelf() {
        guard !isClosing else { return }
        isClosing = true
        thankYouTimer?.cancel()
        thankYouTimer = nil
        view.endEditing(true)
        if !usesSystemSheet {
            animateCardOut { [weak self] in self?.dismiss(animated: false) }
        } else {
            dismiss(animated: true)
        }
    }

    // MARK: UIAdaptivePresentationControllerDelegate (interactive/swipe dismiss)

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        // User swiped the sheet away (without finishing, or during the thank-you).
        isClosing = true
        thankYouTimer?.cancel()
        thankYouTimer = nil
        report(completed: false, dismissed: true)
    }

    // MARK: Custom card animation (iOS 14 fallback)

    private func animateCardIn() {
        view.layoutIfNeeded()
        dimView.alpha = 0
        if theme.position == .center {
            card.alpha = 0
            card.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut]) {
                self.card.alpha = 1
                self.card.transform = .identity
                self.dimView.alpha = 1
            }
        } else {
            card.transform = CGAffineTransform(translationX: 0, y: card.bounds.height)
            UIView.animate(withDuration: 0.32, delay: 0, options: [.curveEaseOut]) {
                self.card.transform = .identity
                self.dimView.alpha = 1
            }
        }
    }

    private func animateCardOut(_ completion: @escaping () -> Void) {
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseIn], animations: {
            if self.theme.position == .center {
                self.card.alpha = 0
                self.card.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
            } else {
                self.card.transform = CGAffineTransform(translationX: 0, y: self.card.bounds.height)
            }
            self.dimView.alpha = 0
        }, completion: { _ in completion() })
    }

    // MARK: Keyboard avoidance

    private func observeKeyboard() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func keyboardWillChange(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let overlap = max(0, view.bounds.maxY - view.convert(frame, from: nil).minY)
        // The base (non-keyboard) bottom inset, e.g. the home indicator.
        let baseBottom = view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom
        // Lift content above the keyboard via the safe-area inset (works in both the system sheet and
        // the custom card), adding `pad` so the button keeps breathing room above the keyboard rather
        // than sitting flush against it. With no keyboard we add nothing — the home-indicator spacing
        // is handled by the layout constraints (max(pad, safeAreaBottom)).
        additionalSafeAreaInsets.bottom = overlap > baseBottom ? (overlap - baseBottom + pad) : 0
        UIView.animate(withDuration: 0.25) { self.view.layoutIfNeeded() }
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        additionalSafeAreaInsets.bottom = 0
        UIView.animate(withDuration: 0.25) { self.view.layoutIfNeeded() }
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}
#endif
