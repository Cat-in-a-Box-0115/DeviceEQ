import CoreGraphics
import Foundation

struct GraphPlotGeometry: Equatable {
  static let leftInset: CGFloat = 42
  static let rightInset: CGFloat = 24
  static let topInset: CGFloat = 20
  static let bottomInset: CGFloat = 24
  static let hitRadius: CGFloat = 12
  static let dragThreshold: CGFloat = 3
  static let gainlessTypes: Set<String> = ["highPass", "lowPass", "notch"]

  let size: CGSize
  var plotWidth: CGFloat { max(0, size.width - Self.leftInset - Self.rightInset) }
  var plotHeight: CGFloat { max(0, size.height - Self.topInset - Self.bottomInset) }
  var isValid: Bool { plotWidth > 0 && plotHeight > 0 }

  static func isGainless(_ type: String) -> Bool {
    gainlessTypes.contains(type)
  }

  static func plottedGain(for band: Band) -> Double {
    isGainless(band.type) ? 0 : band.gain
  }

  func point(frequency: Double, gain: Double) -> CGPoint {
    let w = max(1, plotWidth)
    let h = max(1, plotHeight)
    let clampedFreq = max(20, min(20000, frequency))
    let clampedGain = max(-24, min(24, gain))
    return CGPoint(
      x: Self.leftInset + CGFloat(log10(clampedFreq / 20) / 3) * w,
      y: Self.topInset + CGFloat((24 - clampedGain) / 48) * h)
  }

  func point(for band: Band) -> CGPoint {
    point(frequency: band.frequency, gain: Self.plottedGain(for: band))
  }

  func hitBand(at location: CGPoint, in bands: [Band]) -> UUID? {
    guard isValid else { return nil }
    return bands.map { band -> (UUID, CGFloat) in
      let center = point(for: band)
      return (band.id, hypot(center.x - location.x, center.y - location.y))
    }.filter { $0.1 <= Self.hitRadius }.min(by: { $0.1 < $1.1 })?.0
  }

  func parameters(at location: CGPoint, sampleRate: Double) -> (frequency: Double, gain: Double)? {
    guard isValid, sampleRate.isFinite, sampleRate > 0 else { return nil }
    let nx = max(0, min(1, (location.x - Self.leftInset) / plotWidth))
    let ny = max(0, min(1, (location.y - Self.topInset) / plotHeight))
    let maxFrequency = max(20, min(20000, sampleRate * 0.49))
    let frequency = min(maxFrequency, 20 * pow(1000, Double(nx)))
    let gain = 24 - 48 * Double(ny)
    return (frequency, gain)
  }
}

struct GraphDragState: Equatable {
  enum Action: Equatable {
    case none
    case select(UUID?)
    case drag(bandID: UUID, frequency: Double, gain: Double, started: Bool)
  }

  private(set) var isTracking = false
  private(set) var draggedBand: UUID?
  private(set) var hasExceededThreshold = false
  private(set) var didMutate = false

  mutating func changed(
    startLocation: CGPoint,
    location: CGPoint,
    translation: CGSize,
    size: CGSize,
    bands: [Band],
    sampleRate: Double
  ) -> Action {
    let geometry = GraphPlotGeometry(size: size)
    var selectionChanged = false
    if !isTracking {
      isTracking = true
      hasExceededThreshold = false
      didMutate = false
      draggedBand = geometry.hitBand(at: startLocation, in: bands)
      selectionChanged = true
    }
    if !hasExceededThreshold,
      hypot(translation.width, translation.height) >= GraphPlotGeometry.dragThreshold
    {
      hasExceededThreshold = true
    }
    guard hasExceededThreshold, let bandID = draggedBand,
      let params = geometry.parameters(at: location, sampleRate: sampleRate)
    else {
      return selectionChanged ? .select(draggedBand) : .none
    }
    let started = !didMutate
    didMutate = true
    return .drag(bandID: bandID, frequency: params.frequency, gain: params.gain, started: started)
  }

  mutating func ended() -> Bool {
    let committed = didMutate
    reset()
    return committed
  }

  mutating func reset() {
    isTracking = false
    draggedBand = nil
    hasExceededThreshold = false
    didMutate = false
  }
}
