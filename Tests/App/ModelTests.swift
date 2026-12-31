import Foundation

@main struct ModelTests {
  @MainActor static func main() throws {
    let suite = "DeviceEQ.Tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = AppPreferences(defaults: defaults)
    assert(preferences.showMenuBar && preferences.keepRunning && !preferences.showDockInBackground)
    assert(!preferences.guideCompleted)
    preferences.guideCompleted = true
    preferences.showMenuBar = false
    preferences.showDockInBackground = true
    preferences.keepRunning = false
    let reloadedPreferences = AppPreferences(defaults: defaults)
    assert(reloadedPreferences.guideCompleted, "Completed or skipped setup must stay dismissed across launches")
    assert(!reloadedPreferences.showMenuBar && !reloadedPreferences.keepRunning && reloadedPreferences.showDockInBackground, "Settings must persist independently of device profiles")
    let cache = EQDisplayCache()
    var displayProfile = DeviceProfile(uid: "display-test", deviceName: "Display test")
    displayProfile.bands = (0..<64).map { Band(frequency: 20 * pow(900, Double($0) / 63), gain: Double($0 % 5) - 2) }
    let coldStart = Date()
    let initialHeadroom = cache.effectivePreamp(displayProfile, rate: 48000)
    let initialResponse = cache.response(displayProfile, rate: 48000, channel: 0)
    let coldMs = Date().timeIntervalSince(coldStart) * 1000
    let warmStart = Date()
    for _ in 0..<100 {
      assert(cache.effectivePreamp(displayProfile, rate: 48000) == initialHeadroom)
      assert(cache.response(displayProfile, rate: 48000, channel: 0).count == initialResponse.count)
    }
    let warmMs = Date().timeIntervalSince(warmStart) * 1000
    assert(cache.headroomCalculations == 1 && cache.responseCalculations == 1, "Repeated UI updates must reuse response/headroom calculations")
    var expectedConfig = configFor(displayProfile, rate: 48000)
    assert(initialHeadroom == DEQEffectivePreampDB(&expectedConfig))
    for point in initialResponse { assert(point.db == DEQResponseDB(&expectedConfig, point.frequency, 0)) }
    displayProfile.preamp = -20
    _ = cache.effectivePreamp(displayProfile, rate: 48000)
    _ = cache.response(displayProfile, rate: 48000, channel: 0)
    assert(cache.headroomCalculations == 2 && cache.responseCalculations == 1)
    displayProfile.bands[0].gain = 8
    _ = cache.effectivePreamp(displayProfile, rate: 48000)
    _ = cache.response(displayProfile, rate: 48000, channel: 0)
    _ = cache.response(displayProfile, rate: 44100, channel: 0)
    _ = cache.response(displayProfile, rate: 44100, channel: 1)
    assert(cache.headroomCalculations == 3 && cache.responseCalculations == 4, "EQ edits, sample-rate and channel changes must invalidate the appropriate cache")
    print(String(format: "64-band display: cold %.2f ms; 100 cached reads %.2f ms. Cached values match DSP exactly.", coldMs, warmMs))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(storageURL: folder.appendingPathComponent("profiles.json"), observeAudio: false)
    let uid = "test-speaker"
    store.devices = [OutputDevice(id: 1, uid: uid, name: "Test speaker", channels: 2,
      sampleRate: 48000, isDefault: true, isVirtual: false, managed: false)]
    store.selectedUID = uid
    store.library.profiles[uid] = DeviceProfile(uid: uid, deviceName: "Test speaker")
    store.library.profiles[uid]?.bypass = true
    store.toggleRoute()
    assert(store.current.routeEnabled && !store.current.bypass, "Explicit enable must resume EQ")
    store.edit { $0.preamp = -6 }
    store.toggleRoute()
    store.undo()
    assert(!store.current.routeEnabled && store.current.preamp == 0, "Undo must not re-enable audio")
    store.redo()
    assert(!store.current.routeEnabled && store.current.preamp == -6, "Redo must preserve route state")
    // An in-flight native construction must obey the most recent toggle intent.
    store.creatingRoutes.insert(uid)
    store.toggleRoute()
    assert(store.current.routeEnabled)
    store.toggleRoute()
    assert(!store.current.routeEnabled)
    store.toggleRoute()
    assert(store.current.routeEnabled, "Off/on during construction must keep the final on intent")
    store.markRouteStalled(uid: uid)
    assert(store.eqState(uid: uid) == .unavailable, "A stalled route must not stay Starting forever")
    assert(!store.isEQActive, "Unavailable routes must not animate as active")
    store.stalledRoutes.remove(uid)
    store.creatingRoutes.remove(uid)
    store.toggleRoute()
    store.savePreset(name: " Example ")
    let id = store.current.presets[0].id
    store.edit { $0.preamp = -4 }
    assert(store.activePreset == nil)
    store.savePreset(name: "Example")
    assert(store.current.presets.count == 1 && store.current.presets[0].id == id)
    assert(store.activePreset?.preamp == -4, "Re-saving a name updates it without duplicates")
    store.edit { $0.preamp = -2 }
    store.loadPreset(store.current.presets[0])
    assert(store.activePreset?.id == id && store.current.preamp == -4)
    let loaded = Store(storageURL: folder.appendingPathComponent("profiles.json"), observeAudio: false)
    loaded.devices = store.devices; loaded.selectedUID = uid
    assert(loaded.activePreset?.id == id && !loaded.current.routeEnabled)
    store.library.profiles[uid]?.bypass = true
    store.save()
    let migrated = Store(storageURL: folder.appendingPathComponent("profiles.json"), observeAudio: false)
    migrated.devices = store.devices; migrated.selectedUID = uid
    assert(!migrated.current.bypass && migrated.activePreset?.id == id, "Legacy comparison pause must clear without changing EQ presets")
    assert(!store.canSavePreset(name: "Example"), "Unchanged profiles cannot update")
    let savedCount = store.current.presets.count
    store.savePreset(name: "Example")
    assert(store.current.presets.count == savedCount)
    store.edit { $0.autoHeadroom = false }
    assert(store.canSavePreset(name: "Example") && store.activePreset == nil, "Headroom changes must count as edits")
    store.savePreset(name: "Example")
    assert(store.activePreset?.autoHeadroom == false && !store.canSavePreset(name: "Example"))
    store.edit { $0.autoHeadroom = true }
    store.loadPreset(store.current.presets[0])
    assert(!store.current.autoHeadroom, "Loading must restore saved headroom")
    store.edit { $0.autoHeadroom = true }
    store.savePreset(name: "Example")
    // Legacy ceiling flags must not be applied after removing the feature.
    var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(store.current)) as! [String: Any]
    legacyJSON["limiter"] = true
    let legacyCeiling = try JSONDecoder().decode(DeviceProfile.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
    assert(configFor(legacyCeiling, rate: 48000).limiter == 0)
    assert(legacyCeiling.preamp == store.current.preamp && legacyCeiling.bands == store.current.bands)
    // Existing names match despite case and surrounding whitespace.
    store.edit { $0.preamp = -7 }
    store.savePreset(name: "  eXaMpLe  ")
    assert(store.current.presets.count == 1 && store.current.presets[0].id == id)
    assert(store.presetNamed("EXAMPLE")?.preamp == -7)
    let enabledBefore = store.current.routeEnabled
    let bandsBefore = store.current.bands
    store.deletePreset(id: id)
    assert(store.current.presets.isEmpty && store.activePreset == nil)
    assert(store.current.preamp == -7 && store.current.bands == bandsBefore && store.current.routeEnabled == enabledBefore,
      "Deleting a saved entry must not alter currently playing EQ or routing")
    store.undo()
    assert(store.activePreset?.id == id && store.current.presets.count == 1)
    store.redo()
    assert(store.current.presets.isEmpty && store.current.preamp == -7)
    let deletedReload = Store(storageURL: folder.appendingPathComponent("profiles.json"), observeAudio: false)
    deletedReload.selectedUID = uid
    assert(deletedReload.current.presets.isEmpty, "Deletion must persist")

    var legacy = DeviceProfile(uid: "legacy", deviceName: "Legacy")
    let first = Preset(name: "Reference", bands: [], preamp: -2)
    let active = Preset(name: "Reference", bands: [], preamp: -8)
    let reserved = Preset(name: "Reference (2)", bands: [], preamp: -5)
    let mixedCase = Preset(name: " reference ", bands: [], preamp: -4)
    legacy.presets = [first, active, reserved, mixedCase]
    legacy.activePresetID = active.id; legacy.name = active.name; legacy.preamp = active.preamp
    assert(normalizePresetNames(&legacy))
    assert(legacy.presets.count == 4 && legacy.presets.map { $0.id } == [first.id, active.id, reserved.id, mixedCase.id])
    assert(Set(legacy.presets.map { presetNameKey($0.name) }).count == 4)
    assert(legacy.presets[1].name == "Reference" && legacy.presets[2].name == "Reference (2)")
    assert(legacy.activePresetID == active.id && legacy.preamp == -8)
    assert(legacy.presets.map { $0.preamp } == [-2, -8, -5, -4], "Legacy duplicate EQ settings must all be preserved")
    assert(!normalizePresetNames(&legacy), "Name cleanup must be idempotent")
    legacy.name = "Unsaved imported EQ"
    assert(!normalizePresetNames(&legacy) && legacy.name == "Unsaved imported EQ")
    store.library.profiles[legacy.uid] = legacy
    // Exercise persisted startup cleanup, including fresh collisions.
    store.library.profiles[legacy.uid]?.presets[0].name = "REFERENCE"
    store.save()
    let cleanedReload = Store(storageURL: folder.appendingPathComponent("profiles.json"), observeAudio: false)
    let cleaned = cleanedReload.library.profiles[legacy.uid]!
    assert(cleaned.presets.count == 4 && Set(cleaned.presets.map { presetNameKey($0.name) }).count == 4)
    assert(cleaned.name == "Unsaved imported EQ" && cleaned.activePresetID == active.id)

    // Issue #2: Graph hit-testing, 3pt drag threshold, deselection, clamping, gainless filters, and coalesced Undo.
    let graphStore = Store(storageURL: folder.appendingPathComponent("graph.json"), observeAudio: false)
    let graphUID = "graph-device"
    graphStore.devices = [OutputDevice(id: 10, uid: graphUID, name: "Graph DAC", channels: 2,
      sampleRate: 44100, isDefault: true, isVirtual: false, managed: false)]
    graphStore.selectedUID = graphUID
    let peakBand = Band(type: "peak", frequency: 1000, gain: 6, q: 1.0, channel: "both")
    let nearBand = Band(type: "peak", frequency: 1050, gain: 6, q: 1.0, channel: "both")
    let hpBand = Band(type: "highPass", frequency: 100, gain: 12, q: 0.707, channel: "both")
    let rightBand = Band(type: "peak", frequency: 3000, gain: 9, q: 1.5, channel: "right")
    graphStore.library.profiles[graphUID] = DeviceProfile(
      uid: graphUID, deviceName: "Graph DAC", bands: [peakBand, nearBand, hpBand, rightBand])

    // Right-only band response must evaluate on channel 1 (right), not return flat 0 dB on channel 0.
    let rightDisplayProfile = DeviceProfile(uid: graphUID, deviceName: "Graph DAC", bands: [rightBand])
    let rightOnLeft = graphStore.displayCache.response(rightDisplayProfile, rate: 44100, channel: 0)
    let rightOnRight = graphStore.displayCache.response(rightDisplayProfile, rate: 44100, channel: 1)
    assert(rightOnLeft.allSatisfy { abs($0.db) < 1e-9 }, "Right-only band must be flat on left channel")
    assert((rightOnRight.map(\.db).max() ?? 0) > 8.5, "Right-only band must plot its boost on right channel")

    let graphSize = CGSize(width: 766, height: 244) // plotWidth = 700, plotHeight = 200
    let geometry = GraphPlotGeometry(size: graphSize)
    assert(geometry.isValid && geometry.plotWidth == 700 && geometry.plotHeight == 200)
    assert(!GraphPlotGeometry(size: CGSize(width: 60, height: 40)).isValid)
    assert(GraphPlotGeometry(size: CGSize(width: 60, height: 40)).hitBand(at: .zero, in: [peakBand]) == nil)
    assert(GraphPlotGeometry(size: CGSize(width: 60, height: 40)).parameters(at: .zero, sampleRate: 44100) == nil)

    let peakPoint = geometry.point(for: peakBand)
    let hpPoint = geometry.point(for: hpBand)
    // High-pass band ignores stale gain (+12 dB) and plots/hit-tests at 0 dB.
    assert(abs(hpPoint.y - geometry.point(frequency: 100, gain: 0).y) < 1e-6)
    assert(geometry.hitBand(at: peakPoint, in: graphStore.current.bands) == peakBand.id)
    assert(geometry.hitBand(at: CGPoint(x: peakPoint.x - 11.5, y: peakPoint.y), in: [peakBand]) == peakBand.id)
    assert(geometry.hitBand(at: CGPoint(x: peakPoint.x - 12.5, y: peakPoint.y), in: [peakBand]) == nil)
    assert(geometry.hitBand(at: hpPoint, in: graphStore.current.bands) == hpBand.id)

    // Plain click (< 3 pt) on a band selects it without mutating values or pushing Undo history.
    var drag = GraphDragState()
    let tapStart = drag.changed(
      startLocation: peakPoint, location: CGPoint(x: peakPoint.x + 2, y: peakPoint.y + 1),
      translation: CGSize(width: 2, height: 1), size: graphSize,
      bands: graphStore.current.bands, sampleRate: graphStore.rate)
    assert(tapStart == .select(peakBand.id))
    graphStore.selectedBand = peakBand.id
    assert(!drag.ended(), "Sub-threshold click must not commit a drag edit")
    assert(graphStore.current.bands[0].frequency == 1000 && graphStore.current.bands[0].gain == 6)
    assert((graphStore.history[graphUID] ?? []).isEmpty, "Plain click must not push Undo history")

    // Plain click on empty space clears selection and mutates nothing.
    let emptyPoint = CGPoint(x: 100, y: 30)
    let emptyClick = drag.changed(
      startLocation: emptyPoint, location: emptyPoint, translation: .zero,
      size: graphSize, bands: graphStore.current.bands, sampleRate: graphStore.rate)
    assert(emptyClick == .select(nil))
    graphStore.selectedBand = nil
    assert(!drag.ended())

    // Dragging starting on empty space (even across a band point) clears selection and never mutates any band.
    let emptyDragStart = drag.changed(
      startLocation: emptyPoint, location: emptyPoint, translation: .zero,
      size: graphSize, bands: graphStore.current.bands, sampleRate: graphStore.rate)
    assert(emptyDragStart == .select(nil))
    let emptyDragAcross = drag.changed(
      startLocation: emptyPoint, location: peakPoint,
      translation: CGSize(width: peakPoint.x - emptyPoint.x, height: peakPoint.y - emptyPoint.y),
      size: graphSize, bands: graphStore.current.bands, sampleRate: graphStore.rate)
    assert(emptyDragAcross == .none)
    assert(!drag.ended())
    assert(graphStore.current.bands[0].frequency == 1000 && graphStore.current.bands[0].gain == 6)

    // Multi-frame drag on a band (>= 3 pt): latches threshold so returning near start still tracks,
    // clamps edges/Nyquist, and coalesces into ONE Undo entry.
    let targetDragPoint = geometry.point(frequency: 4000, gain: -6)
    let dragInit = drag.changed(
      startLocation: peakPoint, location: peakPoint, translation: .zero,
      size: graphSize, bands: graphStore.current.bands, sampleRate: graphStore.rate)
    assert(dragInit == .select(peakBand.id))
    graphStore.selectedBand = peakBand.id

    let dragFrame1 = drag.changed(
      startLocation: peakPoint, location: targetDragPoint,
      translation: CGSize(width: targetDragPoint.x - peakPoint.x, height: targetDragPoint.y - peakPoint.y),
      size: graphSize, bands: graphStore.current.bands, sampleRate: graphStore.rate)
    if case .drag(let id, let f1, let g1, let started) = dragFrame1 {
      assert(id == peakBand.id && started && abs(f1 - 4000) < 1 && abs(g1 - (-6)) < 0.05)
      graphStore.beginDragEdit()
      graphStore.updateDragBand(id: id, frequency: f1, gain: g1)
    } else { fatalError("Expected initial drag action") }

    // Dragging back within 1 pt of startLocation after crossing 3 pt must still emit drag updates (no deadzone).
    let nearStart = CGPoint(x: peakPoint.x + 1, y: peakPoint.y)
    let dragFrame2 = drag.changed(
      startLocation: peakPoint, location: nearStart,
      translation: CGSize(width: 1, height: 0), size: graphSize,
      bands: graphStore.current.bands, sampleRate: graphStore.rate)
    if case .drag(let id, let f2, let g2, let started) = dragFrame2 {
      assert(id == peakBand.id && !started && abs(f2 - 1000) < 30 && abs(g2 - 6) < 0.1)
      graphStore.updateDragBand(id: id, frequency: f2, gain: g2)
    } else { fatalError("Expected continued drag action after threshold latch") }

    // Dragging past top-right edge must clamp frequency to <= 0.49 * sampleRate (<= 20 kHz) and gain to +24 dB.
    let pastTopRight = CGPoint(x: graphSize.width + 200, y: -100)
    let dragFrame3 = drag.changed(
      startLocation: peakPoint, location: pastTopRight,
      translation: CGSize(width: 500, height: -200), size: graphSize,
      bands: graphStore.current.bands, sampleRate: graphStore.rate)
    if case .drag(let id, let f3, let g3, let started) = dragFrame3 {
      assert(id == peakBand.id && !started && abs(f3 - 20000) < 1e-6 && abs(g3 - 24) < 1e-6)
      graphStore.updateDragBand(id: id, frequency: f3, gain: g3)
    } else { fatalError("Expected clamped drag action") }
    assert(drag.ended())
    graphStore.endDragEdit()
    assert(graphStore.history[graphUID]?.count == 1, "Multi-frame drag must coalesce into a single Undo entry")
    assert(abs(graphStore.current.bands[0].frequency - 20000) < 1e-6 && abs(graphStore.current.bands[0].gain - 24) < 1e-6)
    graphStore.undo()
    assert(graphStore.current.bands[0].frequency == 1000 && graphStore.current.bands[0].gain == 6,
      "Single Undo must restore pre-drag frequency and gain")
    graphStore.redo()
    assert(abs(graphStore.current.bands[0].frequency - 20000) < 1e-6 && abs(graphStore.current.bands[0].gain - 24) < 1e-6)

    // Dragging a high-pass filter updates frequency without overwriting its preserved gain field,
    // and clamps below Nyquist at lower sample rates (e.g. 16 kHz -> max 7840 Hz).
    let lowRateParams = geometry.parameters(at: pastTopRight, sampleRate: 16000)!
    assert(abs(lowRateParams.frequency - 7840) < 1e-6 && abs(lowRateParams.gain - 24) < 1e-6)
    let pastBottomLeft = CGPoint(x: -50, y: graphSize.height + 50)
    let lowParams = geometry.parameters(at: pastBottomLeft, sampleRate: 44100)!
    assert(abs(lowParams.frequency - 20) < 1e-6 && abs(lowParams.gain - (-24)) < 1e-6)
    graphStore.beginDragEdit()
    graphStore.updateDragBand(id: hpBand.id, frequency: 250, gain: -10)
    graphStore.endDragEdit()
    let updatedHP = graphStore.current.bands.first { $0.id == hpBand.id }!
    assert(abs(updatedHP.frequency - 250) < 1e-6 && updatedHP.gain == 12,
      "Dragging a gain-less filter must update frequency without mutating gain")

    // Issue #4: Sleep/wake, sample-rate change, Bluetooth reconnect, and retry backoff logic.
    let recoveryStore = Store(storageURL: folder.appendingPathComponent("recovery.json"), observeAudio: false)
    let btUID = "airpods-test"
    let btStereo48 = OutputDevice(id: 100, uid: btUID, name: "AirPods", channels: 2,
      sampleRate: 48000, isDefault: true, isVirtual: false, managed: false)
    let btStereo44 = OutputDevice(id: 100, uid: btUID, name: "AirPods", channels: 2,
      sampleRate: 44100, isDefault: true, isVirtual: false, managed: false)
    let btReconnected = OutputDevice(id: 101, uid: btUID, name: "AirPods", channels: 2,
      sampleRate: 48000, isDefault: true, isVirtual: false, managed: false)
    let btMonoHFP = OutputDevice(id: 100, uid: btUID, name: "AirPods", channels: 1,
      sampleRate: 16000, isDefault: true, isVirtual: false, managed: false)

    // Route teardown triggers: healthy vs invalid, disconnected, rate change, mono switch, and AudioObjectID change.
    let healthyStats: [String: Double] = ["invalid": 0, "sampleRate": 48000, "physical": 100]
    assert(!recoveryStore.shouldTearDownRoute(device: btStereo48, stats: healthyStats))
    assert(recoveryStore.shouldTearDownRoute(device: nil, stats: healthyStats), "Disconnected device must tear down")
    assert(recoveryStore.shouldTearDownRoute(device: btStereo48, stats: ["invalid": 1, "sampleRate": 48000, "physical": 100]),
      "HAL-invalidated route must tear down")
    assert(recoveryStore.shouldTearDownRoute(device: btStereo44, stats: healthyStats),
      "Sample-rate change must tear down route so biquads rebuild at new rate")
    assert(recoveryStore.shouldTearDownRoute(device: btReconnected, stats: healthyStats),
      "Recreated AudioObjectID must tear down stale route")
    assert(recoveryStore.shouldTearDownRoute(device: btMonoHFP, stats: ["invalid": 0, "sampleRate": 16000, "physical": 100]),
      "Channel switch to mono HFP must tear down stereo route")

    // deviceState distinguishes AudioObjectID, channels, and sampleRate.
    assert(recoveryStore.deviceState(btStereo48) != recoveryStore.deviceState(btStereo44))
    assert(recoveryStore.deviceState(btStereo48) != recoveryStore.deviceState(btReconnected))
    assert(recoveryStore.deviceState(btStereo48) != recoveryStore.deviceState(btMonoHFP))

    // Transient failures use bounded exponential backoff (1s, 2s, 4s) and stop after max retries,
    // but reset immediately on device-state change (rate/replug) or wake from sleep.
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    assert(recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0))
    recoveryStore.recordRouteFailure(for: btStereo48, permanent: false, now: t0) // attempt 1 -> +1s
    assert(!recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0.addingTimeInterval(0.5)))
    assert(recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0.addingTimeInterval(1.0)))
    recoveryStore.recordRouteFailure(for: btStereo48, permanent: false, now: t0.addingTimeInterval(1.0)) // attempt 2 -> +2s
    assert(!recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0.addingTimeInterval(2.5)))
    assert(recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0.addingTimeInterval(3.0)))
    recoveryStore.recordRouteFailure(for: btStereo48, permanent: false, now: t0.addingTimeInterval(3.0)) // attempt 3 -> +4s
    assert(!recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0.addingTimeInterval(6.5)))
    assert(recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0.addingTimeInterval(7.0)))
    recoveryStore.recordRouteFailure(for: btStereo48, permanent: false, now: t0.addingTimeInterval(7.0)) // attempt 4 > maxTransientRouteRetries
    assert(!recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0.addingTimeInterval(3600)),
      "Transient retries must stay bounded so broken devices do not spin")
    // Reconnect with new AudioObjectID or new sample rate immediately re-enables attempts.
    assert(recoveryStore.canAttemptRouteStart(for: btReconnected, now: t0.addingTimeInterval(7.1)))
    assert(recoveryStore.canAttemptRouteStart(for: btStereo44, now: t0.addingTimeInterval(7.1)))

    // Deterministic incompatibility (mono HFP) does not retry until stereo returns.
    recoveryStore.recordRouteFailure(for: btMonoHFP, permanent: true, now: t0)
    assert(!recoveryStore.canAttemptRouteStart(for: btMonoHFP, now: t0.addingTimeInterval(3600)))
    assert(recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0.addingTimeInterval(1.0)))

    // Sleep/wake resets sleeping flag, stale failures, pending updates, and stalled state.
    recoveryStore.recordRouteFailure(for: btStereo48, permanent: false, now: t0)
    recoveryStore.pendingUpdates.insert(btUID)
    recoveryStore.stalledRoutes.insert(btUID)
    recoveryStore.handleWillSleep()
    assert(recoveryStore.sleeping && recoveryStore.pendingUpdates.isEmpty && recoveryStore.stalledRoutes.isEmpty)
    recoveryStore.handleDidWake()
    assert(!recoveryStore.sleeping && recoveryStore.failedRouteState.isEmpty,
      "Wake must clear sleeping and prior transient failures so routes recover automatically")
    assert(recoveryStore.canAttemptRouteStart(for: btStereo48, now: t0))

    // Stale stalled-route timeout from an older creation generation must not taint a newer creation.
    recoveryStore.creatingRoutes.insert(btUID)
    recoveryStore.creationGeneration[btUID] = 2
    recoveryStore.markRouteStalled(uid: btUID, generation: 1)
    assert(!recoveryStore.stalledRoutes.contains(btUID), "Outdated stall timer must be ignored")
    recoveryStore.markRouteStalled(uid: btUID, generation: 2)
    assert(recoveryStore.stalledRoutes.contains(btUID), "Current stall timer must mark route unavailable")

    // A stalled in-flight creation stays marked unavailable across sleep/wake instead of regressing to .starting.
    recoveryStore.devices = [btStereo48]
    recoveryStore.library.profiles[btUID] = DeviceProfile(uid: btUID, deviceName: btStereo48.name, routeEnabled: true)
    let genBeforeSleep = recoveryStore.refreshGeneration
    recoveryStore.handleWillSleep()
    assert(recoveryStore.refreshGeneration != genBeforeSleep, "Sleep must advance refreshGeneration")
    assert(recoveryStore.stalledRoutes.contains(btUID), "In-flight stalled route must stay stalled")
    let genBeforeWake = recoveryStore.refreshGeneration
    recoveryStore.handleDidWake()
    assert(recoveryStore.refreshGeneration != genBeforeWake, "Wake must advance refreshGeneration")
    assert(recoveryStore.eqState(uid: btUID) == .unavailable, "Hung in-flight creation must stay .unavailable after wake")
    recoveryStore.creatingRoutes.remove(btUID)
    recoveryStore.stalledRoutes.remove(btUID)

    // In-flight route failure after the user turns EQ off must not record a retry failure or overwrite the off message.
    recoveryStore.readyForAudio = true
    recoveryStore.library.profiles[btUID]?.routeEnabled = false
    recoveryStore.failedRouteState.removeAll()
    recoveryStore.handleRouteCreationFailure(uid: btUID, device: btStereo48, error: "Transient HAL error")
    assert(recoveryStore.failedRouteState[btUID] == nil, "Cancelled route failure must not record retry backoff")
    assert(recoveryStore.message.contains("EQ is off"), "Cancelled route failure must preserve off status")

    print("Model regression checks passed: enable/bypass, Undo/Redo routing isolation, rapid toggle intent, named-profile replacement, active profile, reload, graph interaction/drag/deselect, and sleep/wake/reconnect recovery. No audio capture or personal profiles used.")
  }
}
