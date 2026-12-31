//
//  Bridging-Header.h
//  드라이브로그
//
//  카카오내비 길찾기 UI SDK(KNSDK-UI)의 Swift 호출용 헤더.
//  KNSDK.h(umbrella)에는 내비게이션 풀 UI(KNNaviView) 헤더가 포함돼 있지 않아
//  Swift에서 KNNaviView·KNNaviView_GuideStateDelegate를 쓰려면 공식 안내대로
//  브릿징 헤더에서 KNNaviView.h를 함께 노출한다.
//

#import <KNSDK/KNSDK.h>
#import <KNSDK/KNNaviView.h>
#include <string.h>

/// KATEC → WGS84 좌표 변환(0.7.118). Swift 임포터가 이 ObjC 메서드의 이름을 어떤 형태로
/// 가져오는지에 기대지 않게, Bridging Header에서 바로 부른다(DoublePoint.x=경도, y=위도).
static inline DoublePoint KNConvertKATECToWGS84(KNSDK *sdk, SInt32 x, SInt32 y) {
    return [sdk convertKATECToWGS84WithX:x y:y];
}

/// WGS84 → KATEC 좌표 변환(0.7.161). 추천경로 확인 팝업 지도(KNMapView)용.
static inline IntPoint KNConvertWGS84ToKATEC(KNSDK *sdk, double longitude, double latitude) {
    return [sdk convertWGS84ToKATECWithLongitude:longitude latitude:latitude];
}

/// KNSDK 지도(KNMapView) 래퍼(0.7.161).
/// Swift 임포터가 ObjC 메서드 이름을 어떤 형태로 가져오는지에 기대지 않게
/// 모두 Bridging Header에서 직접 호출한다.
static inline BOOL KNMapIsInitialized(KNSDK *sdk) {
    return sdk.initSt == KNSDKInitState_Initialized;
}

static inline BOOL KNMapIsInitializing(KNSDK *sdk) {
    return sdk.initSt == KNSDKInitState_OnInitializing;
}

static inline KNMapView * _Nullable KNMapCreateView(KNSDK *sdk, CGRect frame) {
    return [sdk makeMapViewWithFrame:frame];
}

static inline KNMapTheme * _Nonnull KNMapNightTheme(void) {
    return [KNMapTheme driveNight];
}

static inline KNMapPolyline * _Nonnull KNMapCreatePolyline(void) {
    return [KNMapPolyline polyline];
}

static inline void KNMapPolylineAddPoint(KNMapPolyline *line, FloatPoint point) {
    [line addPoint:point];
}

static inline void KNMapAddPolyline(KNMapView *map, KNMapPolyline *line) {
    [map addPolyline:line];
}

static inline KNMapMarker * _Nonnull KNMapCreateMarker(FloatPoint point) {
    KNMapMarker *marker = [KNMapMarker marker];
    marker.coordinate = point;
    return marker;
}

static inline void KNMapAddMarker(KNMapView *map, KNMapMarker *marker) {
    [map addMarker:marker];
}

static inline void KNMapClearOverlays(KNMapView *map) {
    [map removePolylinesAll];
    [map removeMarkersAll];
}

/// KNMapView가 처음부터 켜 두는 기본 내 위치 마커(파란 화살표)·안내선을 끈다(0.7.166).
/// 추천경로 확인 팝업은 경로 선과 핀만 보여야 하고, 기본 마커는 초기 좌표(서울 중심)에 크게 떠서 가린다.
static inline void KNMapHideUserLocation(KNMapView *map) {
    map.userLocation.isVisible = NO;
    map.userLocation.isVisibleGuideLine = NO;
}

/// 지도 화면을 min~max KATEC 영역에 맞춘다.
static inline void KNMapFitRegion(KNMapView *map, FloatPoint minPoint, FloatPoint maxPoint) {
    KNMapCoordinateRegion *region = [KNMapCoordinateRegion regionWithMin:minPoint max:maxPoint];
    KNMapCameraUpdate *update = [KNMapCameraUpdate fitToRegion:region];
    [map moveCamera:update withUserLocation:NO];
}

/// 백그라운드 유휴 자동 절전(0.8.15): 카카오내비 SDK의 백그라운드 GPS 수신을 켜거나 끈다.
/// 끄면 앱이 백그라운드에 있는 동안 SDK가 따로 위치를 받지 않고, 앱을 다시 열면 원래대로 되돌린다.
static inline void KNSetGPSBackgroundUpdate(KNSDK *sdk, BOOL enabled) {
    [sdk sharedGpsManager].backgroundUpdateType = enabled ? KNGPSBackgroundUpdateType_WhenOnGuide
                                                           : KNGPSBackgroundUpdateType_NotUsed;
}



/// Read-only route query on a temporary KNTrip; never starts or replaces guidance.
/// Use the SDK's declared Objective-C selector rather than relying on Swift naming.
static inline void KNPreviewRoute(KNTrip * _Nonnull trip, SInt32 priority, SInt32 avoid,
    void (^ _Nonnull completion)(KNError * _Nullable, NSArray<KNRoute *> * _Nullable)) {
    [trip routeWithPriority:(KNRoutePriority)priority avoidOptions:avoid completion:completion];
}

/// Match SDK's actual Objective-C encoding rather than guess structure tags.
static inline BOOL KNPreviewDecodeWGS84(NSValue * _Nonnull boxed, DoublePoint * _Nonnull outPoint) {
    if (strcmp(boxed.objCType, @encode(DoublePoint)) != 0) return NO;
    [boxed getValue:outPoint size:sizeof(DoublePoint)];
    return YES;
}

/// Do not mistake a partial waypoint leg for a complete selected trip.
static inline SInt32 KNPreviewViaStatus(KNRoute * _Nonnull route, NSArray<KNPOI *> * _Nonnull vias) {
    SInt32 previous = route.totalDist + 20;
    BOOL missing = NO;
    for (KNPOI *via in vias) {
        KNLocation *loc = [route locationOfPoi:via];
        if (loc == nil) { missing = YES; continue; }
        SInt32 remaining = [route remainDistFromLocation:loc];
        if (remaining < 0 || remaining > route.totalDist + 20 || remaining > previous + 20) return -1;
        previous = remaining;
    }
    return missing ? 0 : 1;
}
