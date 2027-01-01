// SPDX-License-Identifier: GPL-3.0

import { describe, expect, it } from '@ohos/hypium';
import { SystemCastRouteState } from '../../../main/ets/player/cast/SystemCastRouteState';
import { SystemCastPolicy } from '../../../main/ets/player/cast/SystemCastPolicy';

export default function systemCastTest(): void {
  describe('SystemCastPolicy', () => {
    it('replacementLostBeforeDeliveryDisconnectsOldHostExactlyOnce', 0, () => {
      const route = new SystemCastRouteState();
      expect(route.settle(route.acquire('A'))).assertTrue();
      const b = route.acquire('B');
      expect(route.disconnect('B')).assertTrue();
      expect(route.pending()).assertFalse();
      expect(route.settle(b)).assertFalse();
      expect(route.disconnect('A')).assertFalse();
      expect(route.disconnect('B')).assertFalse();
      expect(route.active()).assertFalse();
    });

    it('firstAcquisitionDisconnectDoesNotNotifyOrAcceptLateController', 0, () => {
      const route = new SystemCastRouteState();
      const first = route.acquire('B');
      expect(route.disconnect('B')).assertFalse();
      const retry = route.acquire('B');
      expect(route.settle(first)).assertFalse();
      expect(route.settle(retry)).assertTrue();
      expect(route.disconnect('B')).assertTrue();
    });

    it('oldDisconnectDoesNotCancelReplacementOrAllowDuplicateAcquisition', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      expect(route.connecting('B')).assertTrue();
      expect(route.connecting('B')).assertFalse();
      expect(route.acquire('B', true)).assertEqual(0);
      const b = route.acquire('B');
      expect(route.acquire('B')).assertEqual(0);
      let retired = 0;
      const retire = (): void => { retired++; };
      expect(route.disconnect('A', retire)).assertFalse();
      expect(route.disconnect('A', retire)).assertFalse();
      expect(retired).assertEqual(1);
      expect(route.pending()).assertTrue();
      expect(route.settle(b)).assertTrue();
      expect(route.disconnect('A')).assertFalse();
      expect(route.acquire('B', true)).assertEqual(0);
      expect(route.disconnect('B')).assertTrue();
    });

    it('returnConnectingInvalidatesReplacementBeforeControllerFailure', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      const b = route.acquire('B');
      expect(route.connecting('A')).assertTrue();
      expect(route.settle(b)).assertFalse(); // failed() must not stop the new route
      expect(route.acquire('B', true)).assertEqual(0);
      const a = route.acquire('A');
      expect(route.disconnect('B')).assertFalse();
      expect(route.settle(a)).assertTrue();
      expect(route.connecting('A')).assertFalse();
      expect(route.acquire('A')).assertEqual(0);
    });

    it('directReturnConnectedRejectsLateReplacementSuccess', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      const b = route.acquire('B');
      const a = route.acquire('A');
      expect(route.settle(b)).assertFalse();
      expect(route.acquire('A')).assertEqual(0);
      expect(route.settle(a)).assertTrue();
      expect(route.disconnect('B')).assertFalse();
      expect(route.disconnect('A')).assertTrue();
    });

    it('returnToCurrentHostSupersedesConnectingCandidateOnlyOnce', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      route.connecting('B');
      expect(route.connecting('A')).assertTrue();
      const a = route.acquire('A');
      expect(route.acquire('A')).assertEqual(0);
      expect(route.settle(a)).assertTrue();
      expect(route.pending()).assertFalse();
    });

    it('candidateLossKeepsHostButConfirmedReplacementSupersedesIt', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      route.connecting('B');
      expect(route.disconnect('B')).assertFalse();
      expect(route.tracks('A')).assertTrue();
      expect(route.settle(route.acquire('B'))).assertTrue();
      expect(route.disconnect('A')).assertFalse();
      expect(route.local()).assertTrue();
      expect(route.local()).assertFalse();
    });

    it('thirdDeviceInvalidatesAcquisitionEvenBeforeItsConnectedEvent', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      const b = route.acquire('B');
      route.connecting('C');
      expect(route.settle(b)).assertFalse();
      expect(route.acquire('B')).assertEqual(0);
      const c = route.acquire('C');
      expect(route.disconnect('B')).assertFalse();
      expect(route.settle(c)).assertTrue();
      expect(route.disconnect('A')).assertFalse();
      expect(route.disconnect('C')).assertTrue();
    });

    it('stopDuringHandoffInvalidatesAcquisitionAndAcceptsLocalConfirmation', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      const b = route.acquire('B');
      const stop = route.stop();
      expect(route.stop()).assertEqual(0);
      expect(route.settle(b)).assertFalse();
      expect(route.local()).assertTrue();
      expect(route.active()).assertFalse();
      expect(route.acquire('B')).assertEqual(0);
      expect(route.settle(route.acquire('C'))).assertTrue();
      expect(route.finishStop(stop)).assertFalse();
      expect(route.disconnect('C')).assertTrue();
    });

    it('stopRetiresOldPortButOnlyReplacementLossConfirmsReturn', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      const b = route.acquire('B');
      const stop = route.stop();
      let retired = 0;
      const retire = (): void => { retired++; };
      expect(route.disconnect('A', retire)).assertFalse();
      expect(route.tracks('A')).assertFalse();
      expect(route.stoppingAt(stop)).assertTrue();
      expect(route.pending()).assertTrue();
      expect(route.settle(b)).assertFalse();
      expect(route.disconnect('B', retire)).assertTrue();
      expect(retired).assertEqual(1);
      expect(route.finishStop(stop)).assertFalse();
      expect(route.local()).assertFalse();
      expect(route.active()).assertFalse();
    });

    it('stopReplacementFirstConfirmsOnceWithoutSeparateRetirement', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      const b = route.acquire('B');
      route.stop();
      let retired = 0;
      const retire = (): void => { retired++; };
      expect(route.disconnect('B', retire)).assertTrue();
      expect(route.disconnect('A', retire)).assertFalse();
      expect(retired).assertEqual(0);
      expect(route.settle(b)).assertFalse();
      expect(route.local()).assertFalse();
    });

    it('stopPromiseFirstKeepsConfirmationThroughRetirementAndSnapshots', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      const b = route.acquire('B');
      expect(route.finishStop(route.stop())).assertTrue();
      expect(route.connecting('A')).assertFalse();
      expect(route.acquire('A')).assertEqual(0);
      expect(route.disconnect('A')).assertFalse();
      expect(route.acquire('A')).assertEqual(0);
      expect(route.active()).assertTrue();
      expect(route.acquire('B', true)).assertEqual(0);
      expect(route.acquire('A', true)).assertEqual(0);
      expect(route.settle(b)).assertFalse();
      expect(route.local()).assertTrue();
      expect(route.local()).assertFalse();
      expect(route.disconnect('B')).assertFalse();
      expect(route.acquire('B', true)).assertEqual(0);
      expect(route.connecting('B')).assertTrue();
      expect(route.acquire('B', true)).assertEqual(0);
      expect(route.settle(route.acquire('B'))).assertTrue();
    });

    it('cancelledFirstAcquisitionNeedsFreshConnectingBeforeRetry', 0, () => {
      const route = new SystemCastRouteState();
      const first = route.acquire('B');
      expect(route.finishStop(route.stop())).assertTrue();
      expect(route.acquire('B', true)).assertEqual(0);
      expect(route.connecting('B')).assertTrue();
      const retry = route.acquire('B');
      expect(route.settle(first)).assertFalse();
      expect(route.settle(retry)).assertTrue();
      expect(route.disconnect('B')).assertTrue();
    });

    it('cancelledCandidateCannotConfirmWhileDeliveredOutputRemains', 0, () => {
      const route = new SystemCastRouteState();
      route.settle(route.acquire('A'));
      route.connecting('B');
      expect(route.finishStop(route.stop())).assertTrue();
      expect(route.disconnect('B')).assertFalse();
      expect(route.tracks('A')).assertTrue();
      expect(route.acquire('B', true)).assertEqual(0);
      expect(route.local()).assertTrue();
      expect(route.disconnect('A')).assertFalse();
    });

    it('failedAcquisitionStillAllowsHostStopAndDisconnectConfirmation', 0, () => {
      const route = new SystemCastRouteState();
      const request = route.acquire('B');
      expect(route.settle(request)).assertTrue(); // failed() also waits for stop confirmation
      expect(route.pending()).assertFalse();
      const stop = route.stop();
      expect(route.stoppingAt(stop)).assertTrue();
      expect(route.finishStop(stop)).assertTrue();
      expect(route.disconnect('B')).assertTrue();
      expect(route.active()).assertFalse();
    });

    it('localSnapshotCancelsAcquisitionButDoesNotPromoteOrCancelCandidate', 0, () => {
      const route = new SystemCastRouteState();
      route.connecting('A');
      expect(route.local()).assertFalse();
      expect(route.pending()).assertTrue();
      const a = route.acquire('A');
      expect(route.local()).assertFalse();
      expect(route.settle(a)).assertFalse();
      expect(route.active()).assertFalse();
    });

    it('filterRequiresBothSongAndEligibility', 0, () => {
      expect(SystemCastPolicy.filter(false, true)).assertEqual(0);
      expect(SystemCastPolicy.filter(true, false)).assertEqual(0);
      expect(SystemCastPolicy.filter(true, true)).assertEqual(6);
    });

    it('acceptsCombinedProtocolsButNotLocalOrAudioOnly', 0, () => {
      expect(SystemCastPolicy.supports()).assertFalse();
      expect(SystemCastPolicy.supports(0)).assertFalse();
      expect(SystemCastPolicy.supports(8)).assertFalse();
      expect(SystemCastPolicy.supports(2)).assertTrue();
      expect(SystemCastPolicy.supports(4)).assertTrue();
      expect(SystemCastPolicy.supports(8 | 2 | 4)).assertTrue();
    });

    it('allowsOpaqueIdsButNotPathsOrQueryStrings', 0, () => {
      expect(SystemCastPolicy.id('np-cast-12')).assertEqual('np-cast-12');
      expect(SystemCastPolicy.id('file:///data/test.mp3')).assertEqual('');
      expect(SystemCastPolicy.id('42?token=private')).assertEqual('');
    });

    it('rejectsCredentialsAndLocalUris', 0, () => {
      expect(SystemCastPolicy.publicUri('https://example.com/song.mp3')).assertTrue();
      expect(SystemCastPolicy.publicUri('https://user:pass@example.com/song.mp3')).assertFalse();
      expect(SystemCastPolicy.publicUri('https://example.com/song?access_token=value')).assertFalse();
      expect(SystemCastPolicy.publicUri('file:///data/test.mp3')).assertFalse();
    });

    it('omitsMalformedOrSensitiveLyricsAndMetadata', 0, () => {
      expect(SystemCastPolicy.lyric('not LRC')).assertEqual('');
      expect(SystemCastPolicy.lyric('[00:01.000]https://example.com')).assertEqual('');
      expect(SystemCastPolicy.lyric('[00:01.000]Cookie: private')).assertEqual('');
      expect(SystemCastPolicy.text('/storage/Users/test.mp3')).assertEqual('');
      expect(SystemCastPolicy.text('歌手 A/B')).assertEqual('歌手 A/B');
    });

    it('limitsWholeLrcByUtf8BytesWithoutSplittingCharacters', 0, () => {
      const prefix = '[00:00.000]';
      const line = prefix + '歌'.repeat(13648) + '🎵'; // 11 + 40944 + 4 bytes
      expect(SystemCastPolicy.lyric(line).length).assertEqual(line.length);
      expect(SystemCastPolicy.lyric(line + '1')).assertEqual('');
      expect(SystemCastPolicy.lyric(prefix + '歌'.repeat(14000))).assertEqual('');
    });
  });
}
