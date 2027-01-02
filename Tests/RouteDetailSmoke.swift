import Foundation

@main
struct RouteDetailSmoke {
    static func verifyVehicleETA() {
        typealias A = FinalETASupport.Amount
        let first = A(seconds: 1500, meters: 33000)
        let tail = A(seconds: 300, meters: 600)
        let total = first.adding(tail)
        let tesla = FinalETASupport.freshVehicle(minutes: 56, km: 33, age: 1,
            fresh: true, targetMatches: true, sent: true)!
        precondition(tesla == A(seconds: 3360, meters: 33000))
        precondition(FinalETASupport.tail(sections: [first, tail], expectedCount: 2, total: total) == tail)
        precondition(FinalETASupport.tail(sections: [first], expectedCount: 2, total: total) == nil)
        precondition(FinalETASupport.tail(sections: [first, tail], expectedCount: 2,
            total: A(seconds: 10, meters: 33600)) == nil)
        let hybrid = FinalETASupport.select(vehicle: tesla, tail: tail, isFinal: false, provider: total, fallback: nil)
        precondition(hybrid?.source == .vehicleAndMap && hybrid?.seconds == 3660 && hybrid?.meters == 33600)
        precondition(FinalETASupport.select(vehicle: tesla, tail: nil, isFinal: true, provider: nil, fallback: nil)?.amount == tesla)
        precondition(FinalETASupport.select(vehicle: tesla, tail: nil, isFinal: false, provider: total, fallback: nil)?.source == .map)
        precondition(FinalETASupport.select(vehicle: nil, tail: tail, isFinal: false, provider: total, fallback: nil)?.amount == total)
        precondition(FinalETASupport.select(vehicle: nil, tail: nil, isFinal: false, provider: nil, fallback: total)?.source == .estimate)
        for age in [-1.0, 12.1] {
            precondition(FinalETASupport.freshVehicle(minutes: 56, km: 33, age: age,
                fresh: true, targetMatches: true, sent: true) == nil)
        }
        precondition(FinalETASupport.freshVehicle(minutes: 56, km: 33, age: 1,
            fresh: false, targetMatches: true, sent: true) == nil)
        precondition(FinalETASupport.freshVehicle(minutes: 56, km: 33, age: 1,
            fresh: true, targetMatches: false, sent: true) == nil)
        precondition(FinalETASupport.freshVehicle(minutes: 56, km: 33, age: 1,
            fresh: true, targetMatches: true, sent: false) == nil)
        precondition(FinalETASupport.freshVehicle(minutes: .nan, km: 33, age: 1,
            fresh: true, targetMatches: true, sent: true) == nil)
        let guides = [(alongM: 1000.0, amount: A(seconds: 120, meters: 1000)),
                      (alongM: 3000.0, amount: A(seconds: 300, meters: 2000)),
                      (alongM: 4000.0, amount: A(seconds: 180, meters: 1000))]
        let map = A(seconds: 600, meters: 4000)
        precondition(FinalETASupport.guideTail(guides: guides, boundaryM: 3000, routeEndM: 4000, total: map) == A(seconds: 180, meters: 1000))
        precondition(FinalETASupport.guideTail(guides: guides, boundaryM: 2000, routeEndM: 4000, total: map) == A(seconds: 330, meters: 2000))
        precondition(FinalETASupport.guideTail(guides: Array(guides.dropLast()), boundaryM: 1000, routeEndM: 4000, total: map) == nil)
        precondition(FinalETASupport.guideTail(guides: Array(guides.reversed()), boundaryM: 1000, routeEndM: 4000, total: map) == nil)
    }

    static func main() {
        typealias R = RouteDetailSupport
        precondition(R.timelineLegDistances([11900, 12600, 12800, 13100]) == [11900, 700, 200, 300])
        precondition(R.timelineLegDistances([4000, 7000, 9000]) == [4000, 3000, 2000])
        precondition(R.timelineLegDistances([4000, 9000]) == [4000, 5000]) // filtered list
        precondition(R.timelineLegDistances([7000, 9000]) == [7000, 2000]) // first visible changes
        precondition(R.timelineLegDistances([]).isEmpty)
        precondition(R.timelineLegDistances([0, 0, 20]) == [0, 0, 20])
        precondition(R.timelineLegDistances([10, .nan, 20]) == [10, nil, nil])
        precondition(R.timelineLegDistances([10, 5]) == [10, nil])
        precondition(R.usablePreviewOrigin(latitude: 10, longitude: 20, age: 30, accuracy: 50))
        for (age, accuracy) in [(30.1, 10.0), (-1, 10), (1, 50.1), (1, 0), (1, Double.nan)] {
            precondition(!R.usablePreviewOrigin(latitude: 10, longitude: 20, age: age, accuracy: accuracy))
        }
        precondition(!R.usablePreviewOrigin(latitude: 0, longitude: 0, age: 1, accuracy: 10))
        precondition(!R.usablePreviewOrigin(latitude: .nan, longitude: 20, age: 1, accuracy: 10))
        for missing in [nil, "", "  \n"] as [String?] {
            precondition(!R.hasArrivalBatteryTarget(destination: missing, sampleFresh: true,
                driveFresh: true, drivingContinuity: false))
            precondition(!R.hasArrivalBatteryTarget(destination: missing, sampleFresh: true,
                driveFresh: false, drivingContinuity: true))
        }
        precondition(R.hasArrivalBatteryTarget(destination: "Test destination", sampleFresh: true,
            driveFresh: true, drivingContinuity: false))
        precondition(R.hasArrivalBatteryTarget(destination: "Test destination", sampleFresh: true,
            driveFresh: false, drivingContinuity: true))
        precondition(!R.hasArrivalBatteryTarget(destination: "Test destination", sampleFresh: true,
            driveFresh: false, drivingContinuity: false))
        precondition(!R.hasArrivalBatteryTarget(destination: "Test destination", sampleFresh: false,
            driveFresh: true, drivingContinuity: true))
        precondition(R.arrivalBatteryPercent(19.2) == 19)
        precondition(R.arrivalBatteryPercent(-2) == 0)
        precondition(R.arrivalBatteryPercent(101) == 100)
        precondition(R.arrivalBatteryPercent(.nan) == nil)
        precondition(R.arrivalBatteryPercent(.infinity) == nil)
        precondition(R.arrivalBatteryPercent(nil) == nil)
        print("Arrival battery active-target policy smoke tests passed")
        typealias N = NaviPickedVehicleTransferPolicy
        precondition(N.requestsTransfer(manualPick: true, finalDestination: true, restInsertion: false))
        precondition(!N.requestsTransfer(manualPick: false, finalDestination: true, restInsertion: false))
        precondition(!N.requestsTransfer(manualPick: true, finalDestination: false, restInsertion: false))
        precondition(!N.requestsTransfer(manualPick: true, finalDestination: true, restInsertion: true))
        precondition(N.validCoordinate(latitude: 37, longitude: 127))
        precondition(!N.validCoordinate(latitude: 0, longitude: 0))
        precondition(!N.validCoordinate(latitude: .nan, longitude: 127))
        precondition(!N.validCoordinate(latitude: 91, longitude: 127))
        let request = UUID(), currentGroup = UUID()
        precondition(N.matchesRequest(request: request, activeRequest: request, group: currentGroup, currentGroup: currentGroup))
        precondition(!N.matchesRequest(request: request, activeRequest: UUID(), group: currentGroup, currentGroup: currentGroup))
        precondition(!N.matchesRequest(request: request, activeRequest: request, group: currentGroup, currentGroup: UUID()))
        precondition(!N.matchesRequest(request: request, activeRequest: nil, group: currentGroup, currentGroup: currentGroup))
        precondition(NaviPickedVehicleTransferState.failed.isWarning && !NaviPickedVehicleTransferState.sent.isWarning)
        print("Explicit native-map destination vehicle transfer policy smoke tests passed")
        LiveTollSmoke.run()
        verifyVehicleETA()
        for count in 0...25 {
            let stops = Array(0..<count)
            let groups = RouteDetailSupport.chunks(stops)
            precondition(groups.flatMap { $0 } == stops, "Dropped or reordered remaining stops")
            precondition(groups.allSatisfy { !$0.isEmpty && $0.count <= 6 }, "Directions API limit")
            if count > 0 {
                precondition(groups.last?.last == stops.last, "Final destination missing")
            } else {
                precondition(groups.isEmpty)
            }
        }
        precondition(RouteDetailSupport.chunks(Array(0..<7)) == [[0,1,2,3,4,5],[6]])
        let free = RouteDetailSupport.requestOptions(priority: "FREE")
        precondition(free.priority == "RECOMMEND" && free.avoid == "toll")
        let time = RouteDetailSupport.requestOptions(priority: "TIME")
        precondition(time.priority == "TIME" && time.avoid == nil)
        let recommend = RouteDetailSupport.requestOptions(priority: "RECOMMEND")
        precondition(recommend.priority == "RECOMMEND" && recommend.avoid == nil)
        precondition(RouteDetailSupport.keepsFinalPanel(autoSwitch: true, stopIndex: 2, stopCount: 3, held: false))
        precondition(!RouteDetailSupport.keepsFinalPanel(autoSwitch: true, stopIndex: 2, stopCount: 3, held: true))
        precondition(!RouteDetailSupport.keepsFinalPanel(autoSwitch: true, stopIndex: 1, stopCount: 3, held: false))
        precondition(!RouteDetailSupport.keepsFinalPanel(autoSwitch: false, stopIndex: 2, stopCount: 3, held: false))
        precondition(!RouteDetailSupport.keepsFinalPanel(autoSwitch: true, stopIndex: 0, stopCount: 1, held: false))
        // Native multi-waypoint limits keep ordinary 10-auto + 5-manual routes in one request.
        let allStops = Array(0..<16)
        precondition(RouteDetailSupport.chunks(allStops, maxWaypoints: 15) == [allStops])
        precondition(RouteDetailSupport.chunks(allStops, maxWaypoints: 30) == [allStops])
        let beyond = Array(0..<33)
        precondition(RouteDetailSupport.chunks(beyond, maxWaypoints: 30).map { $0.count } == [31, 2])
        precondition(RouteDetailSupport.chunks(beyond, maxWaypoints: 15).flatMap { $0 } == beyond)
        // Route replacement must invalidate even an outstanding request.
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: true, inFlight: true, hasRoute: true,
            elapsed: 0, movedM: 0, offsetM: nil, visible: false))
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: true, hasRoute: false,
            elapsed: 600, movedM: 2000, offsetM: 200, visible: true))
        // Opening/closing the same cached route doesn't force a request.
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 5, movedM: 5, offsetM: nil, visible: true))
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 60, movedM: 900, offsetM: 10, visible: false))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 300, movedM: 0, offsetM: nil, visible: false))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 31, movedM: 301, offsetM: 10, visible: true))
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 14, movedM: 1000, offsetM: 300, visible: true))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 15, movedM: 100, offsetM: 80, visible: true))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 60, movedM: 100, offsetM: 100, visible: false))
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: false,
            elapsed: 10, movedM: 500, offsetM: nil, visible: true))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: false,
            elapsed: 30, movedM: 0, offsetM: nil, visible: false))
        // Remaining B→C→D: H is projected onto C–D, after A has already passed.
        let ends = [1000.0, 3000.0, 5000.0]
        precondition(RouteDetailSupport.insertionLeg(candidateOffsets: [(0, 900, 800), (1, 800, 2100), (2, 90, 3900)],
            currentAlongM: 150, legEndsM: ends) == 2)
        precondition(RouteDetailSupport.insertionLeg(candidateOffsets: [(1, 75, 2200), (2, 80, 3900)],
            currentAlongM: 150, legEndsM: ends) == nil, "Overlapping/parallel legs are ambiguous")
        precondition(RouteDetailSupport.insertionLeg(candidateOffsets: [(1, 20, 2960)],
            currentAlongM: 150, legEndsM: ends) == nil, "Facility at shared boundary")
        precondition(RouteDetailSupport.insertionLeg(candidateOffsets: [(0, 4, 120), (2, 30, 3900)],
            currentAlongM: 150, legEndsM: ends) == nil, "Already passed facility must not be reinserted on a loop")
        precondition(RouteDetailSupport.insertionLeg(candidateOffsets: [(2, 20, 3900)],
            currentAlongM: 150, legEndsM: [1000, 1000, 5000]) == nil)
        precondition(RouteDetailSupport.insertionLeg(candidateOffsets: [(0, 30, 300)],
            currentAlongM: 50, legEndsM: ends) == 0)
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), h = UUID()
        let proposal = ActiveRestStopInsertion(facilityID: "fixture-H", planID: "plan-1", currentStopID: b,
            previousStopID: c, nextStopID: d, remainingInsertionIndex: 2, previousName: "C", nextName: "D")
        let stops = [a,b,c,d]
        let index = RouteDetailSupport.insertionIndex(proposal, currentPlanID: "plan-1",
            stopIDs: stops, currentIndex: 1, registeredFacilities: [:])
        precondition(index == 3)
        var updated = stops
        updated.insert(h, at: index!)
        precondition(updated == [a,b,c,h,d] && updated[1] == b, "Preserve completed and current stop IDs")
        precondition(RouteDetailSupport.insertionIndex(proposal, currentPlanID: "plan-1",
            stopIDs: stops, currentIndex: 2, registeredFacilities: [:]) == nil, "Reject advanced route")
        precondition(RouteDetailSupport.insertionIndex(proposal, currentPlanID: "plan-2",
            stopIDs: updated, currentIndex: 1, registeredFacilities: [h: "fixture-H"]) == nil)
        precondition(RouteDetailSupport.insertionIndex(proposal, currentPlanID: "plan-1",
            stopIDs: stops, currentIndex: 1, registeredFacilities: [h: "fixture-H"]) == nil, "Reject duplicate even with matching plan")
        precondition(RouteDetailSupport.insertingSwitchDistance(in: [2000, 3000, 4000], stopCount: 4,
            at: 3, defaultM: 1000) == [2000, 3000, 4000, 1000, 1000])
        precondition(RouteDetailSupport.insertingSwitchDistance(in: nil, stopCount: 4,
            at: 3, defaultM: 1000) == nil)
        precondition(!RouteDetailSupport.restVisitEvidence(distanceM: 10, accuracyM: 5,
            parked: false, speedKmh: 90, sampleAge: 0), "Mainline must not advance")
        precondition(!RouteDetailSupport.restVisitEvidence(distanceM: 5, accuracyM: 30,
            parked: true, speedKmh: 0, sampleAge: 0), "Uncertain GPS must not advance")
        precondition(!RouteDetailSupport.restVisitEvidence(distanceM: 10, accuracyM: 5,
            parked: true, speedKmh: 0, sampleAge: 8), "Stale park must not advance")
        precondition(RouteDetailSupport.restVisitEvidence(distanceM: 40, accuracyM: 10,
            parked: true, speedKmh: 0, sampleAge: 1))
        RestAreaSmoke.run()
        // Persistence alone, BLE reconnect, or unrelated GPS movement do not
        // activate the route queue. Idle restored paths never auto-send.
        func queue(_ held: Bool = false, _ arrived: Bool = false, _ ended: Bool = false,
                   _ parkedLong: Bool = false, _ requested: Bool = false, _ matching: Bool = false,
                   _ conflict: Bool = false, _ continuity: Bool = false,
                   _ restoredTravel: Bool = false, _ arrivedRest: Bool = false) -> RouteDetailSupport.QueueActivity {
            RouteDetailSupport.queueActivity(held: held, arrived: arrived, ended: ended,
                parkedLong: parkedLong, recentlyRequested: requested, matchingVehicle: matching,
                conflictingVehicle: conflict, confirmedContinuity: continuity,
                restoredTravelContinuity: restoredTravel, confirmedArrivedRestStop: arrivedRest)
        }
        precondition(queue() == .init(showsRoute: false, allowsAutomation: false))
        precondition(queue(false,false,false,false,true) == .init(showsRoute: true, allowsAutomation: true))
        precondition(queue(false,false,false,false,false,true) == .init(showsRoute: true, allowsAutomation: true))
        precondition(queue(false,false,false,false,false,false,false,true) == .init(showsRoute: true, allowsAutomation: true))
        precondition(queue(false,false,false,false,false,false,false,false,true) == .init(showsRoute: true, allowsAutomation: false),
            "Recent matching driving snapshot + travel can show but not re-send a restored queue")
        precondition(queue(false,false,false,false,false,false,true,true) == .init(showsRoute: false, allowsAutomation: false))
        precondition(queue(true,false,false,false,true,true,false,true) == .init(showsRoute: false, allowsAutomation: false))
        precondition(queue(false,false,false,true,true,true) == .init(showsRoute: false, allowsAutomation: false))
        precondition(queue(false,false,true,false,true,true) == .init(showsRoute: false, allowsAutomation: false))
        precondition(queue(true,true,false,false,false,false,false,false,false,true) == .init(showsRoute: false, allowsAutomation: true),
            "Confirmed real rest visit can hand off without resurrecting held dashboard")
        precondition(queue(true,true,false,true,false,false,false,false,false,true) == .init(showsRoute: false, allowsAutomation: false))
        // Normal auto-routing caption; only real holds keep the safe-stop warning.
        precondition(AutoRouteStatusText.label(handoffWarning: nil, activeAutoRoutingPin: true, autoSwitch: true) == "자동 전환 대기")
        precondition(AutoRouteStatusText.label(handoffWarning: "자동 전환 보류 · 핀 잔류 가능", activeAutoRoutingPin: true, autoSwitch: true) == "안전하게 정차 후 전환")
        precondition(AutoRouteStatusText.label(handoffWarning: nil, activeAutoRoutingPin: false, autoSwitch: true) == "자동 전환")
        precondition(AutoRouteStatusText.label(handoffWarning: nil, activeAutoRoutingPin: false, autoSwitch: false) == "일괄 전송")
        // Kakao confirmation warning is one concise line; counts stay in diagnostics.
        let partialNote = RouteConfirmationCopy.note(incomplete: true)
        precondition(partialNote == "일부 분기 미검증 · 차량 경로가 다를 수 있음")
        precondition(!(partialNote ?? "").contains("제외") && !(partialNote ?? "").contains("단독"))
        precondition(RouteConfirmationCopy.note(incomplete: false) == nil)
        precondition(RouteConfirmationCopy.note(incomplete: true, extras: ["무료 경로 미확인"])
            == "일부 분기 미검증 · 차량 경로가 다를 수 있음 · 무료 경로 미확인")
        let hint = RouteConfirmationCopy.switchHint(verifiedCount: 1)
        precondition(hint == "일반 1~2km·고속도로 2~5km 진입 검증 1곳")
        precondition(!hint.contains("일부 분기"))
        let pinLine = RouteConfirmationCopy.pinLine(autoWaypointCount: 1, switchHint: hint,
            note: partialNote, manualWaypointsEmpty: true)
        precondition(pinLine == "주황 핀: 자동 경유지 1곳 · 일반 1~2km·고속도로 2~5km 진입 검증 1곳", "Pin facts do not repeat the warning")
        let detail = RouteConfirmationCopy.pinDetail(autoWaypointsEmpty: false, note: partialNote)
        let banner = RouteConfirmationCopy.warningBanner(autoWaypointsEmpty: false, note: partialNote)
        precondition(detail == "일부 분기 미검증 · 차량 경로가 다를 수 있음" && banner == nil,
                     "Warning appears exactly once, not stacked in pin/subtitle/banner")
        precondition(!pinLine.contains("미검증") && !(detail ?? "").contains("일부 분기 제외"))
        precondition(RouteConfirmationCopy.warningBanner(autoWaypointsEmpty: false, note: nil) != nil)
        // Candidate generation vs verification exclusion counters stay separate.
        var diag = RouteCandidateDiagnostics()
        diag.divergenceWindows = 3
        diag.unresolvedAlternatives = 1
        diag.highwayProtectionWindows = 2
        diag.pooledCandidates = 12
        diag.selectedCandidates = 3
        diag.generationDroppedCorridor = 1
        diag.geometryExcluded = 1
        diag.legMismatch = 2
        diag.legUnverified = 1
        diag.legSkippedAfterReject = 2
        diag.legQueries = 3
        precondition(diag.generationSummary.contains("후보생성:") && !diag.generationSummary.contains("검증제외:"))
        precondition(diag.verificationSummary.contains("검증제외:") && !diag.verificationSummary.contains("후보생성:"))
        precondition(diag.verificationSummary.contains("단독 불일치 2곳") && diag.verificationSummary.contains("단독 미확인 1곳"))
        precondition(diag.verificationSummary.contains("건너뛴 구간 2개"))
        precondition(diag.summary.contains(diag.generationSummary) && diag.summary.contains(diag.verificationSummary))
        verifyCameraGuidePolicies()
        verifyProtectionPinReselection()
        verifyProtectionAlternatesAndRecovery()
        verifyCandidatePoolAndSubsetRecovery()
        verifyLocalBoundaryAndDeviationDiagnostics()
        verifyViaDirectAndAutoSwitchCrossCheck()
        print("Route detail smoke tests passed")
    }

    /// 0.8.52: rear camera hold, section progress distinction, own average and
    /// same-window protection pin reselection. Synthetic values only.
    static func verifyCameraGuidePolicies() {
        typealias Rear = RearCameraHoldPolicy
        precondition(Rear.roadSignature(name: "합성고속도로", roadType: 0) == "name:합성고속도로")
        precondition(Rear.roadSignature(name: "  ", roadType: 3) == "type:3")
        precondition(Rear.roadSignature(name: nil, roadType: nil) == nil)
        let hold = Rear.evaluate(anchorX: 0, anchorY: 0, anchorAt: 100, currentX: 150, currentY: 0,
            now: 105, anchorRoad: "name:합성고속도로", currentRoad: "name:합성고속도로",
            locationFresh: true, locationAge: 0.5)
        precondition(hold == .hold(movedM: 150))
        // Boundaries are inclusive; a single failed precondition ends hold.
        precondition(Rear.evaluate(anchorX: 0, anchorY: 0, anchorAt: 100, currentX: 200, currentY: 0,
            now: 115, anchorRoad: "name:합성고속도로", currentRoad: "name:합성고속도로",
            locationFresh: true, locationAge: 1) == .hold(movedM: 200))
        precondition(Rear.evaluate(anchorX: 0, anchorY: 0, anchorAt: 100, currentX: 200.1, currentY: 0,
            now: 105, anchorRoad: "name:합성고속도로", currentRoad: "name:합성고속도로",
            locationFresh: true, locationAge: 1) == .end(reason: "거리 초과"))
        precondition(Rear.evaluate(anchorX: 0, anchorY: 0, anchorAt: 100, currentX: 10, currentY: 0,
            now: 115.1, anchorRoad: "name:합성고속도로", currentRoad: "name:합성고속도로",
            locationFresh: true, locationAge: 1) == .end(reason: "시간 초과"))
        precondition(Rear.evaluate(anchorX: 0, anchorY: 0, anchorAt: 100, currentX: 10, currentY: 0,
            now: 105, anchorRoad: "name:합성고속도로", currentRoad: "name:합성고속도로",
            locationFresh: false, locationAge: 1) == .end(reason: "위치 오래됨"))
        precondition(Rear.evaluate(anchorX: 0, anchorY: 0, anchorAt: 100, currentX: 10, currentY: 0,
            now: 105, anchorRoad: "name:합성고속도로", currentRoad: "name:합성고속도로",
            locationFresh: true, locationAge: 2.6) == .end(reason: "위치 오래됨"))
        precondition(Rear.evaluate(anchorX: 0, anchorY: 0, anchorAt: 100, currentX: 10, currentY: 0,
            now: 105, anchorRoad: "name:합성고속도로", currentRoad: "name:다른도로",
            locationFresh: true, locationAge: 1) == .end(reason: "도로 다름"))
        precondition(Rear.evaluate(anchorX: 0, anchorY: 0, anchorAt: 100, currentX: 10, currentY: 0,
            now: 105, anchorRoad: "name:합성고속도로", currentRoad: nil,
            locationFresh: true, locationAge: 1) == .end(reason: "도로 다름"))

        typealias Section = SectionCameraGuidePolicy
        // Only a passed/moving-away start or end point camera is suppressed.
        precondition(Section.suppressesPointSectionCamera(passed: true, straightDistanceM: 100, bestDistanceM: 100))
        precondition(!Section.suppressesPointSectionCamera(passed: false, straightDistanceM: 100, bestDistanceM: 100))
        precondition(!Section.suppressesPointSectionCamera(passed: false, straightDistanceM: 124, bestDistanceM: 100))
        precondition(Section.suppressesPointSectionCamera(passed: false, straightDistanceM: 126, bestDistanceM: 100))
        precondition(!Section.suppressesPointSectionCamera(passed: false, straightDistanceM: 4870, bestDistanceM: nil))
        precondition(Section.updatedBestDistance(previous: nil, distanceM: 500) == 500)
        precondition(Section.updatedBestDistance(previous: 500, distanceM: 450) == 450)
        precondition(Section.updatedBestDistance(previous: 450, distanceM: 4870) == 450)
        // Own average only after a confirmed entry with continuous samples.
        precondition(Section.ownAverageKmh(entryConfirmed: false, continuous: true, sampleCount: 10,
            elapsedSeconds: 20, traveledM: 400) == nil)
        precondition(Section.ownAverageKmh(entryConfirmed: true, continuous: false, sampleCount: 10,
            elapsedSeconds: 20, traveledM: 400) == nil)
        precondition(Section.ownAverageKmh(entryConfirmed: true, continuous: true, sampleCount: 4,
            elapsedSeconds: 20, traveledM: 400) == nil)
        precondition(Section.ownAverageKmh(entryConfirmed: true, continuous: true, sampleCount: 10,
            elapsedSeconds: 4.9, traveledM: 400) == nil)
        precondition(Section.ownAverageKmh(entryConfirmed: true, continuous: true, sampleCount: 10,
            elapsedSeconds: 20, traveledM: 99) == nil)
        precondition(Section.ownAverageKmh(entryConfirmed: true, continuous: true, sampleCount: 5,
            elapsedSeconds: 10, traveledM: 200) == 72)
        // SDK average always wins; own average is only the missing-SDK fallback.
        precondition(Section.displayedAverage(sdkAvgKmh: 65, ownAvgKmh: 72) == 65)
        precondition(Section.displayedAverage(sdkAvgKmh: nil, ownAvgKmh: 72) == 72)
        precondition(Section.displayedAverage(sdkAvgKmh: 0, ownAvgKmh: 72) == 72)
        precondition(Section.displayedAverage(sdkAvgKmh: nil, ownAvgKmh: nil) == nil)

        var tracker = SectionAverageTracker()
        tracker.begin(key: "S1", now: 0, entryConfirmed: true, position: (0, 0))
        for step in 1...5 {
            tracker.record(position: (Double(step) * 20, 0), now: TimeInterval(step))
        }
        precondition(tracker.ownAverage(now: 5) == 72)
        tracker.record(position: (160, 0), now: 9)
        precondition(!tracker.continuous && tracker.ownAverage(now: 9) == nil)
        var mid = SectionAverageTracker()
        mid.begin(key: "S2", now: 0, entryConfirmed: false, position: (0, 0))
        for step in 1...5 {
            mid.record(position: (Double(step) * 20, 0), now: TimeInterval(step))
        }
        precondition(mid.ownAverage(now: 5) == nil, "Mid-section entry must not look like a whole-section average")
        mid.begin(key: "S3", now: 10, entryConfirmed: true, position: (0, 0))
        precondition(mid.sampleCount == 0 && mid.traveledM == 0 && mid.key == "S3")
    }

    static func verifyProtectionPinReselection() {
        typealias Policy = ProtectionPinReselection
        let planned = [Policy.PlannedPin(alongM: 1000, requirementIDs: [0]),
                       Policy.PlannedPin(alongM: 20000, requirementIDs: [1])]
        let alternates: [Int: [Double]] = [0: [2500, 500, 1600], 1: [19000]]
        var policy = Policy()
        // Closest untried alternate inside the same window is tried first.
        let first = policy.chooseNext(planned: planned, keptAlongM: [20000], alternates: alternates)
        precondition(first == Policy.Choice(requirementID: 0, alongM: 500, fromAlongM: 1000, distanceFromFailedM: 500))
        precondition(policy.attempts == 1)
        // Next choice skips the already tried alternate.
        let second = policy.chooseNext(planned: planned, keptAlongM: [20000], alternates: alternates)
        precondition(second?.alongM == 1600 && second?.requirementID == 0)
        precondition(policy.attempts == 2)
        precondition(policy.chooseNext(planned: planned, keptAlongM: [20000], alternates: alternates) == nil,
                     "Reselection attempts stay bounded")
        policy.finishVerification(fullyVerified: true)
        precondition(policy.accepted == 1)
        // Already covered requirements are never reselected.
        var covered = Policy()
        precondition(covered.chooseNext(planned: planned, keptAlongM: [1000, 20000], alternates: alternates) == nil)
        // An alternate too close to a kept pin is rejected.
        var spaced = Policy()
        precondition(spaced.chooseNext(planned: planned, keptAlongM: [520, 20000],
            alternates: [0: [500], 1: []]) == nil)
        // Failed verification does not count as accepted; no alternates means fall back to dropping.
        var failed = Policy()
        _ = failed.chooseNext(planned: planned, keptAlongM: [20000], alternates: alternates)
        failed.finishVerification(fullyVerified: false)
        precondition(failed.accepted == 0)
        precondition(failed.chooseNext(planned: planned, keptAlongM: [20000],
            alternates: alternates)?.alongM == 1600)
        var none = Policy()
        precondition(none.chooseNext(planned: planned, keptAlongM: [20000],
            alternates: [0: []]) == nil)
        var diag = RouteCandidateDiagnostics()
        diag.protectionReselectAttempts = 2
        diag.protectionReselectAccepted = 1
        precondition(diag.verificationSummary.contains("보호구간 재선정 시도 2회"))
        precondition(diag.verificationSummary.contains("통과 1회"))
    }

    /// 0.8.53: same-window alternate collection (even when a covering pin exists and
    /// past dense top-12 samples), single-pin recovery and non-identifying failure
    /// diagnostics. Synthetic values only.
    static func verifyProtectionAlternatesAndRecovery() {
        typealias Window = ProtectionWindowAlternates
        // A covering branch pin already sits in the window: alternates are still
        // collected, never re-including the covering pin, all ≥300m apart.
        let covering = [1000.0, 1150.0, 1400.0, 1700.0, 2000.0, 2500.0, 2800.0]
        let picked = Window.select(orderedAlongM: covering, anchors: [1000])
        precondition(picked == [1400, 1700, 2000])
        precondition(!picked.contains(1000))
        precondition(zip([1000] + picked, picked).allSatisfy { abs($1 - $0) >= 300 })
        // With those alternates the reselector replaces a failed covering branch pin.
        var coveringPolicy = ProtectionPinReselection()
        let coveringChoice = coveringPolicy.chooseNext(
            planned: [.init(alongM: 1000, requirementIDs: [0])],
            keptAlongM: [], alternates: [0: picked])
        precondition(coveringChoice == ProtectionPinReselection.Choice(
            requirementID: 0, alongM: 1400, fromAlongM: 1000, distanceFromFailedM: 400))
        precondition(coveringPolicy.attempts == 1)

        // More than 12 dense samples within 300m of the anchor: the old prefix(12)
        // left no alternate; iterating the whole ranked list yields spaced ones.
        var dense: [Double] = []
        for index in 0..<12 { dense.append(50 + Double(index) * 20) }
        dense += [320, 640, 960, 1280, 1600]
        precondition(Window.select(orderedAlongM: Array(dense.prefix(12)), anchors: [0]).isEmpty)
        let spaced = Window.select(orderedAlongM: dense, anchors: [0])
        precondition(spaced == [320, 640, 960])
        precondition(zip(spaced, spaced.dropFirst()).allSatisfy { $0.1 - $0.0 >= 300 })
        precondition(Window.maxWindowCandidates == 3 && Window.minSpacingM == ProtectionPinReselection.minSpacingM)
        precondition(Window.isSpaced(alongM: 1300, from: [1000]))
        precondition(!Window.isSpaced(alongM: 1299, from: [1000]))

        // Single failed pin recovery: each failed pin once, bounded attempts.
        var recovery = SinglePinRecovery()
        precondition(recovery.chooseNext(failed: [1200, 24000]) == 1200)
        precondition(recovery.chooseNext(failed: [1200, 24000]) == 24000)
        precondition(recovery.chooseNext(failed: [1200, 24000, 99999]) == nil)
        precondition(recovery.attempts == SinglePinRecovery.attemptLimit)

        // Non-identifying standalone failure reasons (numbers/codes only).
        precondition(StandaloneFailureTally.reason(startGapM: 42.3, endGapM: 5.4,
            shapeMatched: true, earlyHandoffValid: true, touchingPins: 2) == "시작점차=42m·도착점차=5m·간선=2")
        precondition(StandaloneFailureTally.reason(startGapM: 3, endGapM: 80,
            shapeMatched: true, earlyHandoffValid: nil, touchingPins: 1) == "시작점차=3m·도착점차=80m·간선=1")
        precondition(StandaloneFailureTally.reason(startGapM: 4, endGapM: 6,
            shapeMatched: false, earlyHandoffValid: true, touchingPins: 2)
            == "경로형상불일치(시작점차=4m·도착점차=6m·간선=2)")
        precondition(StandaloneFailureTally.reason(startGapM: 4, endGapM: 6,
            shapeMatched: true, earlyHandoffValid: false, touchingPins: 1)
            == "조기전환미달(시작점차=4m·도착점차=6m·간선=1)")
        precondition(StandaloneFailureTally.reason(startGapM: nil, endGapM: nil,
            shapeMatched: false, earlyHandoffValid: nil, touchingPins: 2) == "응답없음(간선=2)")
        var tally = StandaloneFailureTally()
        tally.record(startGapM: 42.3, endGapM: 5.4, shapeMatched: true, earlyHandoffValid: true, touchingPins: 1)
        tally.record(startGapM: 4, endGapM: 6, shapeMatched: false, earlyHandoffValid: true, touchingPins: 2)
        tally.record(startGapM: 4, endGapM: 35, shapeMatched: true, earlyHandoffValid: true, touchingPins: 1)
        tally.record(startGapM: 4, endGapM: 6, shapeMatched: true, earlyHandoffValid: false, touchingPins: 2)
        tally.record(startGapM: nil, endGapM: nil, shapeMatched: false, earlyHandoffValid: nil, touchingPins: 1)
        precondition(tally.startGap == 1 && tally.endGap == 1 && tally.shapeMismatch == 1
            && tally.earlyHandoff == 1 && tally.noResponse == 1)
        precondition(tally.edge0 == 0 && tally.edge1 == 3 && tally.edge2 == 2)
        precondition(tally.summary.contains("시작점차 1회") && tally.summary.contains("경로형상불일치 1회"))
        precondition(tally.summary.contains("간선=0/1/2: 0/3/2"))

        // Whole-route mismatch reasons split by cause (FREE included).
        typealias Mismatch = FullRouteMismatchTally
        precondition(Mismatch.reason(durationOverSec: 37.4, shapeMatched: true, pinsMatched: true, tollFare: 0)
            == "시간초과=37초")
        precondition(Mismatch.reason(durationOverSec: 0, shapeMatched: false, pinsMatched: false, tollFare: nil)
            == "형상불일치")
        precondition(Mismatch.reason(durationOverSec: 0, shapeMatched: true, pinsMatched: false, tollFare: 1200)
            == "핀위치불일치·유료통행료=1200원")
        precondition(Mismatch.reason(durationOverSec: -5, shapeMatched: true, pinsMatched: true, tollFare: 800)
            == "유료통행료=800원")
        var mismatches = Mismatch()
        mismatches.record(durationOverSec: 37.4, shapeMatched: true, pinsMatched: true, tollFare: 0)
        mismatches.record(durationOverSec: 0, shapeMatched: false, pinsMatched: false, tollFare: 1200)
        precondition(mismatches.timeOver == 1 && mismatches.shape == 1 && mismatches.toll == 1)
        precondition(mismatches.summary == "시간초과 1회 · 형상불일치 1회 · 핀위치불일치 0회 · 유료통행료 1회")

        // Diagnostics summary carries alternates count and non-identifying reasons.
        var diag = RouteCandidateDiagnostics()
        diag.protectionAlternates = 3
        diag.singlePinRecoveryAttempts = 2
        diag.standaloneFailures = tally
        diag.mismatchReasons = mismatches
        precondition(diag.failureSummary.contains("보호대체후보 3개"))
        precondition(diag.failureSummary.contains("단독 재검증 시도 2회"))
        precondition(diag.failureSummary.contains("단독실패사유:"))
        precondition(diag.failureSummary.contains("시간초과 1회"))
        precondition(diag.summary.contains(diag.failureSummary))
    }

    /// 0.8.57: general/FREE divergence alternates, protection-window exclusion tally,
    /// FREE 1-second rounding slack vs strict shape gate, reduced pin subset recovery
    /// and per-edge numeric failure detail. Synthetic values only.
    static func verifyCandidatePoolAndSubsetRecovery() {
        // General divergence / FREE (no highway windows) alternate selection.
        typealias Div = DivergenceAlternateSupport
        var tally = AlternateExclusionTally()
        let orderedByRequirement: [Int: [(candidate: Int, alongM: Double)]] = [
            0: [(1, 4800), (2, 5600), (3, 5900), (4, 6500), (5, 7200)],
            1: [(6, 12000), (7, 12600)],
            2: []
        ]
        let picked = Div.choose(
            requirements: [0, 1, 2],
            ordered: { orderedByRequirement[$0] ?? [] },
            anchors: [5000],
            accept: { _, candidate in candidate != 2 },
            tally: &tally)
        // Requirement 0: 4800 is within 300m of the anchor, candidate 2 fails the corridor
        // gate, the rest are ≥300m apart and capped at maxPerRequirement.
        precondition(picked.filter { $0.requirement == 0 }.map(\.alongM) == [5900, 6500, 7200])
        precondition(picked.filter { $0.requirement == 1 }.map(\.alongM) == [12000, 12600])
        precondition(picked.filter { $0.requirement == 2 }.isEmpty)
        precondition(tally.spacing == 1 && tally.corridor == 1 && tally.zeroWindows == 1)
        precondition(Div.maxPerRequirement == 3 && Div.minSpacingM == 300)

        // Protection window exclusion reasons when alternates end up at 0.
        var exclusions = AlternateExclusionTally()
        exclusions.record(.spacing, count: 2)
        exclusions.record(.roadName)
        exclusions.record(.approach, count: 3)
        exclusions.record(.boundary)
        exclusions.record(.turn)
        exclusions.record(.corridor, count: 2)
        exclusions.zeroWindows = 1
        precondition(exclusions.total == 10)
        precondition(exclusions.summary == "간격 2 · 도로명 1 · 진입거리 3 · 경계 1 · 회전 1 · 코리도어 2 · 대체0개창 1")
        var merged = AlternateExclusionTally()
        merged.merge(exclusions)
        precondition(merged == exclusions)

        // FREE 1-second rounding slack only; shape/pin gates stay strict.
        typealias Whole = WholeRouteAcceptancePolicy
        precondition(Whole.accepts(durationOverSec: 1.0, shapeMatched: true, pinsMatched: true, priority: "FREE"))
        precondition(!Whole.accepts(durationOverSec: 1.01, shapeMatched: true, pinsMatched: true, priority: "FREE"))
        precondition(!Whole.accepts(durationOverSec: 0.5, shapeMatched: false, pinsMatched: true, priority: "FREE"),
                     "Shape mismatch never passes on FREE rounding slack")
        precondition(!Whole.accepts(durationOverSec: 0.5, shapeMatched: true, pinsMatched: false, priority: "FREE"))
        precondition(!Whole.accepts(durationOverSec: 0.2, shapeMatched: true, pinsMatched: true, priority: "RECOMMEND"),
                     "Rounding slack applies to FREE only")
        precondition(Whole.accepts(durationOverSec: 0, shapeMatched: true, pinsMatched: true, priority: "OPTIMAL"))
        precondition(!Whole.exceedsTime(durationOverSec: 1, priority: "FREE"))
        precondition(Whole.exceedsTime(durationOverSec: 1.001, priority: "FREE"))
        precondition(Whole.exceedsTime(durationOverSec: 0.001, priority: "RECOMMEND"))
        precondition(Whole.exceedsTime(durationOverSec: .nan, priority: "FREE"))
        precondition(Whole.reportableOverSeconds(durationOverSec: 0.5, priority: "FREE") == 0)
        precondition(Whole.reportableOverSeconds(durationOverSec: 2.5, priority: "FREE") == 2.5)
        precondition(Whole.reportableOverSeconds(durationOverSec: 2.5, priority: "RECOMMEND") == 2.5)

        // Full-route mismatch: reduced pin subset recovery.
        typealias Subset = PinSubsetRecovery
        var recovery = Subset()
        let planned3 = [
            Subset.PlannedPin(alongM: 1000, requirementIDs: [0]),
            Subset.PlannedPin(alongM: 5000, requirementIDs: [1]),
            Subset.PlannedPin(alongM: 9000, requirementIDs: [2])
        ]
        // Dropping one pin keeps 2 requirements; ties resolve by alongM order.
        precondition(recovery.chooseNext(planned: planned3) == [1000, 5000])
        let pair = [planned3[0], planned3[1]]
        // Reducing the failed 2-pin pair reaches a single pin.
        precondition(recovery.chooseNext(planned: pair) == [1000])
        precondition(recovery.chooseNext(planned: pair) == [5000])
        precondition(recovery.attempts == 3)
        precondition(!recovery.canAttempt)
        precondition(recovery.chooseNext(planned: pair) == nil)
        // Already-expanded sets are skipped without consuming an attempt.
        var excluded = Subset()
        precondition(excluded.chooseNext(planned: pair, excluding: [[1000]]) == [5000])
        precondition(excluded.attempts == 1)

        // Simulate: 2-pin set fails whole-route; reduced 1-pin set passes strict shape
        // and FREE toll==0, so one verified pin survives instead of dropping all pins.
        var simulation = Subset()
        let failedPair = [Subset.PlannedPin(alongM: 2000, requirementIDs: [0]),
                          Subset.PlannedPin(alongM: 8000, requirementIDs: [1])]
        var survived: [Double] = []
        var steps = 0
        var current = failedPair
        while steps < 4, let reduced = simulation.chooseNext(planned: current) {
            steps += 1
            let singlePass = reduced == [2000]
                && Whole.accepts(durationOverSec: 0.6, shapeMatched: true, pinsMatched: true, priority: "FREE")
            if singlePass { survived = reduced; break }
            current = reduced.map { Subset.PlannedPin(alongM: $0, requirementIDs: []) }
        }
        precondition(survived == [2000] && simulation.attempts == 1)

        // Per-edge numeric failure detail (arrival gap, heading, deviation).
        typealias Detail = StandaloneLegDetail
        func line(lat: Double, lonStart: Double, lonEnd: Double, count: Int) -> [Detail.Point] {
            (0...count).map { i in
                let t = Double(i) / Double(count)
                return (lat: lat, lon: lonStart + (lonEnd - lonStart) * t, alongM: t * 1000)
            }
        }
        let expectedLine = line(lat: 37.5, lonStart: 127.0, lonEnd: 127.0113, count: 10)
        // Same road drawn slightly differently: no deviation, same arrival heading.
        let same = Detail.measure(expected: expectedLine, actual: expectedLine)
        precondition(same != nil && same!.maxDeviationM < 1 && same!.cumulativeDeviationM < 1)
        precondition(same!.directionAligned && (same!.directionDeltaDegrees ?? 99) < 1)
        // Same general path, but a ~300m middle stretch is drawn 80m north: small detour with
        // the same arrival heading (looks like a cartographic representation difference).
        let northShift = 80.0 / 111_320.0
        let detour = expectedLine.map { p -> Detail.Point in
            p.alongM > 300 && p.alongM < 620
                ? (lat: p.lat + northShift, lon: p.lon, alongM: p.alongM) : p
        }
        let detourMeasure = Detail.measure(expected: expectedLine, actual: detour)
        precondition(detourMeasure != nil)
        precondition(detourMeasure!.maxDeviationM > 70 && detourMeasure!.maxDeviationM < 90)
        precondition(detourMeasure!.cumulativeDeviationM > 150 && detourMeasure!.cumulativeDeviationM < 450)
        precondition(detourMeasure!.deviationRatioPercent > 10 && detourMeasure!.deviationRatioPercent < 50)
        precondition(detourMeasure!.directionAligned)
        // Actual route turns onto another heading just before arrival.
        let branchEnd: [Detail.Point] = [
            (lat: 37.5, lon: 127.0, alongM: 0.0),
            (lat: 37.5, lon: 127.0102, alongM: 900.0),
            (lat: 37.5009, lon: 127.0102, alongM: 1000.0)
        ]
        let directionMeasure = Detail.measure(expected: expectedLine, actual: branchEnd)
        precondition(directionMeasure != nil)
        precondition(directionMeasure!.directionDeltaDegrees != nil && !directionMeasure!.directionAligned)
        let detailText = Detail.text(for: detourMeasure!, startGapM: 4, endGapM: 80, touchingPins: 1)
        precondition(detailText.contains("도착점차=80m") && detailText.contains("시작점차=4m"))
        precondition(detailText.contains("방향=일치(") && detailText.contains("최대이탈="))
        precondition(detailText.contains("누적이탈=") && detailText.contains("%"))
        precondition(detailText.hasSuffix("간선=1"))

        // Diagnostics carry exclusion reasons, subset attempts and capped per-edge details.
        var diag = RouteCandidateDiagnostics()
        diag.protectionExclusions = exclusions
        diag.subsetRecoveryAttempts = 2
        for index in 0..<6 { diag.recordStandaloneDetail("상세\(index)") }
        precondition(diag.standaloneFailureDetailTotal == 6)
        precondition(diag.standaloneFailureDetails.count == RouteCandidateDiagnostics.maxStandaloneDetails)
        precondition(diag.standaloneFailureDetails.first == "상세0")
        diag.standaloneFailureDetails = [detailText]
        diag.standaloneFailureDetailTotal = 1
        precondition(diag.failureSummary.contains("보호대체후보 0개"))
        precondition(diag.failureSummary.contains("보호창제외(간격 2 · 도로명 1 · 진입거리 3"))
        precondition(diag.failureSummary.contains("핀축소 재검증 시도 2회"))
        precondition(diag.failureSummary.contains("실패간선상세[1/1]: \(detailText)"))
        precondition(diag.failureSummary.contains("전체경로불일치사유:"))
    }

    /// 0.8.58: Kakao destination-snap local boundary exception (25.3m same-direction
    /// mainline vs opposite direction/parallel road) and deviation start/rejoin/
    /// destination diagnostics. Synthetic values only.
    static func verifyLocalBoundaryAndDeviationDiagnostics() {
        typealias Boundary = StandaloneBoundaryPolicy
        precondition(Boundary.strictToleranceM == 25)
        precondition(StandaloneFailureTally.endpointToleranceM == Boundary.strictToleranceM)
        let snap253 = Boundary.Snap(totalGapM: 25.3, lateralM: 25.1, longitudinalM: 3.2,
                                    directionDeltaDegrees: 5, bodyMaxDeviationM: 4)
        // 서울역→인천공항 25.3m(측방 25.1m·방향 5°·본선 연속) 국소 경계 허용.
        precondition(Boundary.allowsLocalBoundary(startGapM: 0.8, snap: snap253,
                                                   branchRadiusM: 50, shapeMatched: true))
        // branchRadius가 25m 기준 이하로 좁으면 허용하지 않는다(로컬 상한은 40m).
        precondition(!Boundary.allowsLocalBoundary(startGapM: 0.8, snap: snap253,
                                                    branchRadiusM: 25, shapeMatched: true))
        // 역방향/반대 차로(137°/161°/165°)는 절대 허용하지 않는다.
        for angle in [137.0, 161.0, 165.0] {
            let opposite = Boundary.Snap(totalGapM: 25.3, lateralM: 25.1, longitudinalM: 3.2,
                                          directionDeltaDegrees: angle, bodyMaxDeviationM: 4)
            precondition(!Boundary.allowsLocalBoundary(startGapM: 0.8, snap: opposite,
                                                        branchRadiusM: 50, shapeMatched: true))
        }
        let unknownDirection = Boundary.Snap(totalGapM: 25.3, lateralM: 25.1, longitudinalM: 3.2,
                                              directionDeltaDegrees: nil, bodyMaxDeviationM: 4)
        precondition(!Boundary.allowsLocalBoundary(startGapM: 0.8, snap: unknownDirection,
                                                    branchRadiusM: 50, shapeMatched: true))
        // 다른 노드(길이방향 −47m) 스냅은 계속 제외.
        let otherNode = Boundary.Snap(totalGapM: 47.6, lateralM: 5.1, longitudinalM: -47,
                                      directionDeltaDegrees: 5, bodyMaxDeviationM: 4)
        precondition(!Boundary.allowsLocalBoundary(startGapM: 0.8, snap: otherNode,
                                                    branchRadiusM: 90, shapeMatched: true))
        // 국소 상한 40m를 넘는 측방 오차는 제외.
        let wideLateral = Boundary.Snap(totalGapM: 43, lateralM: 43, longitudinalM: 2,
                                        directionDeltaDegrees: 5, bodyMaxDeviationM: 4)
        precondition(!Boundary.allowsLocalBoundary(startGapM: 0.8, snap: wideLateral,
                                                    branchRadiusM: 90, shapeMatched: true))
        // 나란한 다른 도로(본선 이탈)·형상 불일치·출발점 오차·25m 이내는 대상 아님.
        let bodyOff = Boundary.Snap(totalGapM: 25.3, lateralM: 25.1, longitudinalM: 3.2,
                                    directionDeltaDegrees: 5, bodyMaxDeviationM: 22)
        precondition(!Boundary.allowsLocalBoundary(startGapM: 0.8, snap: bodyOff,
                                                    branchRadiusM: 50, shapeMatched: true))
        precondition(!Boundary.allowsLocalBoundary(startGapM: 0.8, snap: snap253,
                                                    branchRadiusM: 50, shapeMatched: false))
        precondition(!Boundary.allowsLocalBoundary(startGapM: 30, snap: snap253,
                                                    branchRadiusM: 50, shapeMatched: true))
        precondition(!Boundary.allowsLocalBoundary(startGapM: nil, snap: snap253,
                                                    branchRadiusM: 50, shapeMatched: true))
        let within = Boundary.Snap(totalGapM: 24.9, lateralM: 24.8, longitudinalM: 2,
                                   directionDeltaDegrees: 5, bodyMaxDeviationM: 4)
        precondition(!Boundary.allowsLocalBoundary(startGapM: 0.8, snap: within,
                                                    branchRadiusM: 50, shapeMatched: true))
        precondition(Boundary.viaPinToleranceM(branchRadiusM: 50) == 40)
        precondition(Boundary.viaPinToleranceM(branchRadiusM: 35) == 35)
        // 0.8.59: via 조회 상한은 핀 수 비례(핀 1곳 4회)로 올리되 절대 상한 10회다.
        precondition(Boundary.viaAttemptCap(pinCount: 1) == 4)
        precondition(Boundary.viaAttemptCap(pinCount: 3) == 8)
        precondition(Boundary.viaAttemptCap(pinCount: 4) == StandaloneBoundaryPolicy.maxViaAttemptsLimit)
        precondition(Boundary.viaAttemptCap(pinCount: 10) == 10)
        precondition(StandaloneBoundaryPolicy.maxViaAttemptsLimit == 10)
        let accepted = Boundary.acceptedDetail(snap: snap253, touchingPins: 1)
        precondition(accepted.contains("국소경계허용") && accepted.contains("도착점차=25m"))
        precondition(accepted.contains("측방=25m") && accepted.contains("방향=일치(5°)"))
        precondition(accepted.contains("본선이탈=4m") && accepted.hasSuffix("간선=1)"))

        // 0.8.58: 이탈 시작·재합류·도착까지 거리 진단(출발부 이탈, 핀 직전 재합류, 공항 출구부).
        typealias Detail = StandaloneLegDetail
        let metersPerLat = 111_320.0
        func line(latShift: Double = 0, from: Double = 0, to: Double = 0, step: Double = 40) -> [Detail.Point] {
            stride(from: 0.0, through: 10000.0, by: step).map { along in
                let shifted = along >= from && along <= to ? latShift : 0
                return (lat: shifted / metersPerLat, lon: along / metersPerLat, alongM: along)
            }
        }
        let baseLine = line()
        // ③ 공항 출구부(출발 1.0~3.0km) 80m 미세 분기.
        let exitSplit = line(latShift: 80, from: 1000, to: 3000)
        let exitMeasure = Detail.measure(expected: baseLine, actual: exitSplit)!
        precondition(exitMeasure.deviationSpans.count == 1)
        let exitText = Detail.deviationText(exitMeasure, endLabel: "핀")
        precondition(exitText.contains("이탈시작=출발+1.0km(10%)"))
        precondition(exitText.contains("재합류=핀 전 7.0km"))
        precondition(exitText.contains("도착까지=9.0km"))
        precondition(exitText.contains("이탈구간=1개"))
        let exitDetail = Detail.text(for: exitMeasure, startGapM: 4, endGapM: 12, touchingPins: 1)
        precondition(exitDetail.contains("이탈시작=출발+1.0km(10%)") && exitDetail.hasSuffix("간선=1"))
        // ① 출발부부터 8km 다른 고속도로(80m 옆)로 달리다 핀 전 합류.
        let departureSplit = line(latShift: 80, from: 0, to: 8000)
        let departureMeasure = Detail.measure(expected: baseLine, actual: departureSplit)!
        let departureText = Detail.deviationText(departureMeasure, endLabel: "핀")
        precondition(departureText.contains("이탈시작=출발+0m(0%)"))
        precondition(departureText.contains("재합류=핀 전 2.0km"))
        precondition(departureText.contains("도착까지=10.0km"))
        // ② 핀 직전(9.8km) 재합류: 이탈 시작 2.0km, 재합류는 핀 0.2km 전.
        let rejoinSplit = line(latShift: 80, from: 2000, to: 9800)
        let rejoinMeasure = Detail.measure(expected: baseLine, actual: rejoinSplit)!
        let rejoinText = Detail.deviationText(rejoinMeasure, endLabel: "핀")
        precondition(rejoinText.contains("이탈시작=출발+2.0km(20%)"))
        precondition(rejoinText.contains("재합류=핀 전 200m"))
        // 이탈 없음·25m 미만 스냅은 이탈 구간으로 세지 않는다.
        let sameMeasure = Detail.measure(expected: baseLine, actual: baseLine)!
        precondition(Detail.deviationText(sameMeasure, endLabel: "핀") == "이탈시작=없음")
        let snap20 = line(latShift: 20, from: 1000, to: 3000)
        precondition(Detail.measure(expected: baseLine, actual: snap20)!.deviationSpans.isEmpty)
        // 전체 경로 불일치 상세(도착 라벨).
        let wholeText = Detail.wholeRouteSummary(expected: baseLine, actual: exitSplit)
        precondition(wholeText.hasPrefix("전체경로이탈상세: "))
        precondition(wholeText.contains("이탈시작=출발+1.0km(10%)"))
        precondition(wholeText.contains("재합류=도착 전 7.0km"))
        precondition(wholeText.contains("최대이탈=80m") && wholeText.contains("누적이탈="))

        // 진단 요약에 국소 경계 허용·via 조회·전체 경로 이탈 상세가 들어간다.
        var diag = RouteCandidateDiagnostics()
        diag.viaCheckAttempts = 1
        diag.recordLocalBoundary(accepted)
        diag.recordWholeRouteMismatchDetail(wholeText)
        precondition(diag.localBoundaryAccepted == 1 && diag.localBoundaryDetails.count == 1)
        precondition(diag.failureSummary.contains("국소경계허용 1회"))
        precondition(diag.failureSummary.contains("국소경계 via조회 1회"))
        precondition(diag.failureSummary.contains("국소경계허용상세[1]: \(accepted)"))
        precondition(diag.failureSummary.contains(wholeText))
        precondition(diag.failureSummary.contains("via직접허용 0회"))
        precondition(diag.failureSummary.contains("자동전환교차검증 허용 0회 · 수동유지 0회"))
        // 기존 안전 기준 유지: 25m 엄격 기준·FREE 1초 여유 그대로.
        precondition(Boundary.strictToleranceM == StandaloneFailureTally.endpointToleranceM)
        precondition(WholeRouteAcceptancePolicy.accepts(durationOverSec: 1.0, shapeMatched: true,
                                                        pinsMatched: true, priority: "FREE"))
        precondition(!WholeRouteAcceptancePolicy.accepts(durationOverSec: 0.5, shapeMatched: false,
                                                         pinsMatched: true, priority: "FREE"))
    }
    /// 0.8.59: strict destination 실패 뒤 `via` 직접 승인과 자동 전환(단일 destination)의
    /// 네이버 단독 destination 교차검증 정책. Synthetic values only.
    static func verifyViaDirectAndAutoSwitchCrossCheck() {
        typealias Policy = ViaAutoSwitchPolicy
        // 핀 투영 허용은 via와 같은 min(40m, branchRadius).
        precondition(Policy.pinToleranceM(branchRadiusM: 50) == 40)
        precondition(Policy.pinToleranceM(branchRadiusM: 35) == 35)
        precondition(Policy.directionLimitDegrees == 45)

        // 0.8.59: 20:19 실호출 유형(카카오 destination 113m/1,071m·3구간)이 국소경계 게이트를
        // 통과하지 못해도 via 직접 승인으로 기록되고, 기존 국소경계허용과 구분된다.
        typealias Boundary = StandaloneBoundaryPolicy
        let snap113 = Boundary.Snap(totalGapM: 113.2, lateralM: 113.2, longitudinalM: 0,
                                    directionDeltaDegrees: 4.2, bodyMaxDeviationM: 1071)
        precondition(!Boundary.allowsLocalBoundary(startGapM: 0, snap: snap113,
                                                    branchRadiusM: 50, shapeMatched: false),
                     "StandaloneBoundaryPolicy gate must never be relaxed")
        let direct = Boundary.viaDirectDetail(snap: snap113, touchingPins: 1)
        precondition(direct.hasPrefix("via직접허용(") && direct.contains("도착점차=113m"))
        precondition(direct.contains("방향=일치(4°)") && direct.hasSuffix("간선=1)"))
        let directOpposite = Boundary.viaDirectDetail(
            snap: Boundary.Snap(totalGapM: 32.8, lateralM: 32.7, longitudinalM: -1.4,
                                directionDeltaDegrees: 168.3, bodyMaxDeviationM: 487), touchingPins: 2)
        precondition(directOpposite.contains("방향=불일치(168°)") && directOpposite.hasSuffix("간선=2)"))
        precondition(Boundary.viaDirectDetail(snap: nil, touchingPins: 0).contains("도착점차=?"))

        // via만 통과하고 네이버 교차검증에 실패하면 수동 유지(자동 전환 금지).
        let keyMissing = Policy.decision(naverKeyAvailable: false, responseReceived: false,
                                         sameMainlineAndDirection: false, switchLeadValid: false)
        precondition(keyMissing == .manual(reason: "네이버 키 없음") && !keyMissing.isAllowed)
        let noResponse = Policy.decision(naverKeyAvailable: true, responseReceived: false,
                                         sameMainlineAndDirection: false, switchLeadValid: false)
        precondition(noResponse == .manual(reason: "네이버 교차검증 미응답") && !noResponse.isAllowed)
        let mismatched = Policy.decision(naverKeyAvailable: true, responseReceived: true,
                                         sameMainlineAndDirection: false, switchLeadValid: true)
        precondition(mismatched == .manual(reason: "네이버 교차검증 불일치") && !mismatched.isAllowed)
        let leadMissing = Policy.decision(naverKeyAvailable: true, responseReceived: true,
                                          sameMainlineAndDirection: true, switchLeadValid: false)
        precondition(leadMissing == .manual(reason: "네이버 전환거리 미충족") && !leadMissing.isAllowed)

        // via + 네이버 단독 destination 교차검증을 모두 통과해야 자동 전환 허용.
        let allowed = Policy.decision(naverKeyAvailable: true, responseReceived: true,
                                      sameMainlineAndDirection: true, switchLeadValid: true)
        precondition(allowed == .allowed && allowed.isAllowed)
        let allowedDetail = Policy.detail(allowed, touchingPins: 1)
        precondition(allowedDetail.contains("자동전환교차검증 허용")
                     && allowedDetail.contains("방향≤45°") && allowedDetail.hasSuffix("간선=1)"))
        let manualDetail = Policy.detail(mismatched, touchingPins: 2)
        precondition(manualDetail.contains("자동전환 수동유지(네이버 교차검증 불일치")
                     && manualDetail.hasSuffix("간선=2)"))

        // 진단 요약에 via직접허용·자동전환교차검증 카운터·상세가 구분되어 들어간다.
        var diag = RouteCandidateDiagnostics()
        diag.viaCheckAttempts = 3
        diag.viaCrossCheckAttempts = 2
        diag.recordViaDirect(direct)
        diag.recordViaCrossCheck(allowed: true, detail: allowedDetail)
        diag.recordViaCrossCheck(allowed: false, detail: manualDetail)
        precondition(diag.viaDirectAccepted == 1 && diag.viaDirectDetails.count == 1)
        precondition(diag.viaCrossCheckAllowed == 1 && diag.viaCrossCheckManual == 1)
        precondition(diag.failureSummary.contains("국소경계허용 0회"))
        precondition(diag.failureSummary.contains("via직접허용 1회"))
        precondition(diag.failureSummary.contains("via직접허용상세[1]: \(direct)"))
        precondition(diag.failureSummary.contains("자동전환교차검증 허용 1회 · 수동유지 1회 · 네이버교차조회 2회"))
        precondition(diag.failureSummary.contains("자동전환교차상세[2]: \(allowedDetail) / \(manualDetail)"))
        for index in 0..<5 { diag.recordViaDirect("추가\(index)") }
        precondition(diag.viaDirectAccepted == 6
                     && diag.viaDirectDetails.count == RouteCandidateDiagnostics.maxViaDirectDetails)

        // 사용자 안내: 수동 유지(일괄 전송)일 때 자동 전환 힌트를 바꾸고 경고 배너를 한 줄 남긴다.
        precondition(RouteConfirmationCopy.switchHint(verifiedCount: 1) ==
                     "일반 1~2km·고속도로 2~5km 진입 검증 1곳")
        precondition(RouteConfirmationCopy.switchHint(verifiedCount: 2, autoSwitchAllowed: false)
                     == RouteConfirmationCopy.manualSwitchHint)
        precondition(RouteConfirmationCopy.manualSwitchHint == "자동 전환 비활성 · 일괄 전송(수동)")
        precondition(RouteConfirmationCopy.warningBanner(autoWaypointsEmpty: false, note: nil,
                                                         autoSwitchAllowed: false)
                     == "자동 전환 교차검증 미통과 핀 포함 · 일괄 전송(자동 전환 없음)")
        precondition(RouteConfirmationCopy.warningBanner(autoWaypointsEmpty: false, note: nil)
                     != nil)
    }
}

struct RestAreaSmoke {
    static func run() {
        typealias Site = RestAreaSupport.Site
        let a = Site(name: "서울만남의광장휴게소", route: "경부고속도로", direction: "부산방향")
        let b = Site(name: "서울만남(부산)휴게소", route: "경부선", direction: "부산", officialCode: "fixture-one")
        precondition(RestAreaSupport.equivalent(a, b, spatialM: 100, alongM: 100))
        let opposite = Site(name: "서울만남(서울)휴게소", route: "경부선", direction: "서울")
        precondition(!RestAreaSupport.equivalent(a, opposite, spatialM: 20, alongM: 20))
        let otherRoad = Site(name: b.name, route: "다른노선", direction: b.direction)
        precondition(!RestAreaSupport.equivalent(a, otherRoad, spatialM: 20, alongM: 20))
        let otherName = Site(name: "서울휴게소", route: b.route, direction: b.direction)
        precondition(!RestAreaSupport.equivalent(a, otherName, spatialM: 20, alongM: 20))
        precondition(!RestAreaSupport.equivalent(a, b, spatialM: 900, alongM: 100))
        let unnamedDirection = Site(name: "서울만남의광장휴게소")
        precondition(RestAreaSupport.equivalent(unnamedDirection, b, spatialM: 100, alongM: 100))
        precondition(!RestAreaSupport.equivalent(unnamedDirection, b, spatialM: 200, alongM: 200))
        precondition(RestAreaSupport.liveAvailability([2,3,4,5]) == 1)
        precondition(RestAreaSupport.liveAvailability([3,3,4]) == 0)
        precondition(RestAreaSupport.liveAvailability([2,9]) == nil)
        precondition(RestAreaSupport.liveAvailability([1,3]) == nil)
        precondition(RestAreaSupport.liveAvailability([2,3], stale: true) == nil)
        precondition(RestAreaSupport.coalescedStatus(lhs: 2, lhsDate: "20260101000000", rhs: 3, rhsDate: "20260101000100") == 3)
        precondition(RestAreaSupport.coalescedStatus(lhs: 2, lhsDate: nil, rhs: 3, rhsDate: nil) == 9)
        let forward: [(alongM: Double, offsetM: Double)] = [(1000, 5), (3000, 8), (5000, 1)]
        let backward: [(alongM: Double, offsetM: Double)] = [(0, 5), (2000, 8), (4000, 1)]
        precondition(RestAreaSupport.isOrderedSuffix(oldLength: 5000, newLength: 4000, forward: forward, backward: backward))
        precondition(!RestAreaSupport.isOrderedSuffix(oldLength: 5000, newLength: 4000, forward: [(1000, 5), (3000, 90), (5000, 1)], backward: backward))
        precondition(!RestAreaSupport.isOrderedSuffix(oldLength: 5000, newLength: 4000, forward: [(1000, 5), (3000, 8), (2000, 1), (5000, 1)], backward: backward))
        precondition(!RestAreaSupport.isOrderedSuffix(oldLength: 5000, newLength: 3000, forward: forward, backward: backward))
        struct Row { let station: String; let charger: String; let status: Int }
        let rows = [Row(station: "A", charger: "1", status: 2), Row(station: "A", charger: "1", status: 3),
                    Row(station: "B", charger: "1", status: 2)]
        let unique = RestAreaSupport.uniqueRows(rows, key: { "\($0.station)|\($0.charger)" }) { a, b in
            Row(station: a.station, charger: a.charger,
                status: RestAreaSupport.coalescedStatus(lhs: a.status, lhsDate: nil, rhs: b.status, rhsDate: nil))
        }
        precondition(unique.count == 2 && unique["A|1"]?.status == 9 && unique["B|1"]?.status == 2)
        precondition(RestAreaSupport.mayRetry(attempts: 2))
        precondition(!RestAreaSupport.mayRetry(attempts: 3))
        print("Rest-area identity, route suffix and charger status policy passed")
    }
}

struct LiveTollSmoke {
    static func run() {
        typealias Gate = LiveTollSupport.Gate
        let now = Date(timeIntervalSince1970: 100)
        let a = Gate(id: "a", name: "합성 A", remainM: 500, expectedWon: 1200)
        let b = Gate(id: "b", name: "합성 B", remainM: 100, expectedWon: nil)
        let duplicate = Gate(id: "a2", name: a.name, remainM: 495, expectedWon: 1200)
        let other = Gate(id: "c", name: a.name, remainM: 840, expectedWon: 100)
        precondition(LiveTollSupport.deduplicated([a, b, duplicate, other]).count == 3)
        let conflict = Gate(id: "a3", name: a.name, remainM: 495, expectedWon: 1800)
        precondition(LiveTollSupport.deduplicated([a, conflict]).first?.expectedWon == nil)
        precondition(LiveTollSupport.expectedFare(0) == nil && LiveTollSupport.expectedFare(-1) == nil)
        var tracker = LiveTollSupport()
        let first = tracker.update(gates: [a,b], hereRemainM: 540, totalM: 1000,
                                   observedAt: now, now: now)
        precondition(first.nearest?.id == "a" && first.nearest?.distanceM == 40 && first.nearest?.expectedWon == 1200)
        let later = now.addingTimeInterval(1)
        let passed = tracker.update(gates: [a,b], hereRemainM: 480, totalM: 1000,
                                    observedAt: later, now: later)
        precondition(passed.nearest?.id == "a" && passed.nearest?.isJustPassed == true)
        precondition(passed.upcoming.first?.id == "b")
        let jitterTime = now.addingTimeInterval(2)
        let jitter = tracker.update(gates: [a,b], hereRemainM: 510, totalM: 1000,
                                    observedAt: jitterTime, now: jitterTime)
        precondition(!jitter.upcoming.contains { $0.id == "a" })
        let expired = now.addingTimeInterval(7)
        let next = tracker.update(gates: [a,b], hereRemainM: 420, totalM: 1000,
                                  observedAt: expired, now: expired)
        precondition(next.nearest?.id == "b" && next.nearest?.expectedWon == nil)
        precondition(tracker.update(gates: [a,b], hereRemainM: 400, totalM: 1000,
                                    observedAt: now, now: expired).nearest == nil)
        var slow = LiveTollSupport()
        _ = slow.update(gates: [a], hereRemainM: 503, totalM: 1000, observedAt: now, now: now)
        _ = slow.update(gates: [a], hereRemainM: 496, totalM: 1000, observedAt: later, now: later)
        let gradual = slow.update(gates: [a], hereRemainM: 490, totalM: 1000,
                                  observedAt: jitterTime, now: jitterTime)
        precondition(gradual.nearest?.isJustPassed == true)
        var jump = LiveTollSupport()
        _ = jump.update(gates: [a], hereRemainM: 540, totalM: 1000, observedAt: now, now: now)
        precondition(jump.update(gates: [a], hereRemainM: 470, totalM: 1000,
                                 observedAt: expired, now: expired).nearest == nil)
        var newRoute = LiveTollSupport()
        let startedBeyond = newRoute.update(gates: [a,b], hereRemainM: 470, totalM: 1000,
                                             observedAt: now, now: now)
        precondition(startedBeyond.nearest?.id == "b" && startedBeyond.nearest?.isJustPassed == false)
        precondition(newRoute.update(gates: [a,b], hereRemainM: -1, totalM: 1000,
                                     observedAt: now, now: now).nearest == nil)
        print("SDK toll gates direction, dedup, passage, unknown-fare and stale policies passed")
    }
}
