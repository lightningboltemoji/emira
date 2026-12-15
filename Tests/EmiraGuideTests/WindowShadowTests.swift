import CoreGraphics
import Foundation
import QuartzCore
import Testing
import EmiraMotion
@testable import EmiraGuide

@Suite struct WindowShadowTests {

    /// No single compromise stands in for both: a stand-in shadowed with the wrong one is a halo.
    @Test func theTwoShadowsAreNotAVariantOfEachOther() {
        #expect(WindowShadow.focused.radius > WindowShadow.unfocused.radius * 2)
        #expect(WindowShadow.focused.drop > WindowShadow.unfocused.drop * 2)
        #expect(WindowShadow.focused.opacity > WindowShadow.unfocused.opacity)
        #expect(WindowShadow.of(focused: true) == .focused)
        #expect(WindowShadow.of(focused: false) == .unfocused)
    }

    @Test func scalingTakesTheLengthsAndLeavesTheOpacity() {
        let half = WindowShadow.focused.scaled(by: 0.5)
        #expect(half.radius == WindowShadow.focused.radius / 2)
        #expect(half.drop == WindowShadow.focused.drop / 2)
        #expect(half.opacity == WindowShadow.focused.opacity)
        #expect(WindowShadow.focused.scaled(by: 1) == .focused)
    }

    /// Three σ is where a Gaussian's tail ends, and the silhouette is dropped before it is blurred, so
    /// the far side reaches by both.
    @Test func reachIsThreeSigmaPastTheDrop() {
        #expect(WindowShadow.focused.reach == 20 * 3 + 17.5)
        #expect(WindowShadow.maxReach == WindowShadow.focused.reach)
        #expect(WindowShadow.maxReach > WindowShadow.unfocused.reach)
    }

    /// A `CIMotionBlur` clips to the layer carrying it, so a margin short of either is a hard edge
    /// that appears only while a window moves.
    @MainActor @Test func theSmearPadLeavesRoomForTheWidestShadowAndTheLongestSmear() {
        #expect(SmearLayer.margin >= CGFloat(WindowShadow.maxReach))
        #expect(SmearLayer.margin >= CGFloat(Smear.maxSigma) * 3)
        #expect(SmearLayer.margin == CGFloat(Smear.maxSigma) * 3 + CGFloat(WindowShadow.maxReach))
    }

    /// `shadowOffset` is `y`-up, so a shadow that drops has a negative height.
    @MainActor @Test func applyingADropNegatesItForTheLayer() {
        let layer = CALayer()
        WindowShadow.focused.apply(to: layer)
        #expect(layer.shadowOpacity == WindowShadow.focused.opacity)
        #expect(layer.shadowRadius == CGFloat(WindowShadow.focused.radius))
        #expect(layer.shadowOffset == CGSize(width: 0, height: -WindowShadow.focused.drop))
    }
}
