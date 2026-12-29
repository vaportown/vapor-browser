#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Required XCTest execution budgets; SwiftPM compilation/planning is separate."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

GROUPS = {'VaporBrowserCoreTests': 'swift_test_ms', 'VaporBrowserUITests': 'native_ui_test_sum_ms',
          'VaporBrowserRemoteViewTests': 'remote_view_test_ms'}
IDENTIFIER = re.compile(r'^[A-Za-z_]\w*\.[A-Za-z_]\w*/[A-Za-z_]\w*$')
CASE_LINE = re.compile(r"^Test Case ", re.MULTILINE)
EVENT = re.compile(r"^Test Case '-\[([\w.]+) (\w+)\]' (started|passed|failed|skipped)\b", re.MULTILINE)
DURATION = re.compile(r"^Test Case '-\[([\w.]+) (\w+)\]' passed \((\d+\.\d+) seconds\)", re.MULTILINE)
CORE = 'VaporBrowserCoreTests'
UI = 'VaporBrowserUITests'
# The SQLite fault simulation restarts its own store. Its packages are
# synthetic, so it never needs the bundled catalog used by the other cases.
FAULT_SIMULATION = 'VaporBrowserCoreTests.SiteCapabilityTests/testDeterministicFaultSimulationPreservesAllCapabilityInvariants'
# Keep the repair and large Reddit projections serial with bulk grading.
# All three launch time-limited QuickJS workers and the grader fills every
# available core. The MCP tests use the same process-local catalog for opRepair.
REPAIR_PROJECTION = 'VaporBrowserCoreTests.CapabilityRepairTests/testRepairChangesTheProjectionAndKeepsTheBundledRequest'
CATALOG_CORE = {'VaporBrowserCoreTests.' + suite for suite in (
    'BuiltInCapabilitiesTests', 'ProviderFixtureCoverageTests',
    'RedditCapabilityTests', 'McpDispatcherTests',
)}
# Setup exercises a full install in each temporary home. The other repairs
# use synthetic packages and remove their unique temporary stores at teardown.
PRIVATE_CORE = {'VaporBrowserCoreTests.AgentSetupTests', 'VaporBrowserCoreTests.CapabilityRepairTests'}
OPERATION_CORE = {'VaporBrowserCoreTests.' + suite for suite in (
    'OperationAdmissionTests', 'SocialWriteUncertaintyTests', 'CapabilityHealthTests', 'HTTPBodyReaderTests',
)}
# Substack creates a new history and a private package per test. Keep it
# with the other standalone site and history fixtures.
HISTORY_CORE = {'VaporBrowserCoreTests.' + suite for suite in (
    'BrowserHistoryTests', 'LinkedInWriteUncertaintyTests', 'PublicSocialCapabilityTests', 'SubstackCapabilityTests', 'SiteCapabilityTests',
)}
# Both seeded ledgers run in memory. Leave the trace exporter and validator
# in the original process. The batch worker cases stop, restart and pause a few
# workers. They mostly wait, so keep them off the longer catalog process.
LEDGER_CORE = {'VaporBrowserCoreTests.' + suite for suite in ('EngramLedgerTests', 'EngramBatchWorkerTests')}
LEDGER_SIMULATION = 'VaporBrowserCoreTests.SimulationTests/testDeterministicSimulation100SeedsBy150Steps'
# These offscreen fixtures own independent stores and write distinct checkpoint files.
# New or unrecognized cases stay in the original serial process by default.
# Keep both picker cases and the verification page in the original process.
# They share the same stateless WKWebView. These handoffs own separate windows.
WINDOW_UI = {
    # The icon picker owns a compact window, sheet, and checkpoint.
    # It does not share the element pickers' WebKit view.
    UI + '.BrowserWorkspaceTests/testChooseProfileIconFromSidebarWithoutOpeningTheProfile',
    # The local and phone approval sheets use their own window, test keys,
    # and three distinct checkpoints. Run them apart from phone cancellation.
    UI + '.PasskeyBridgeTests/testEmbeddedApprovalNamesBothSitesBeforeOfferingAPhoneCodeOrLocalSignIn',
    UI + '.DesktopBrowserWindowTests/testAddressNavigationAndRecovery',
    # The two public sites share the address fixture's nonpersistent store. Each simulated
    # Threads page opens its own view in the store for stateless pages.
    UI + '.PublicSocialPageTests/testBundledScriptsProjectSimulatedPublicPagesAndStopAtDialogs',
    UI + '.ThreadsCapabilityDOMTests/testThreadsFollowChecksTheProfileHeaderAndUnfollowDialog',
    UI + '.ThreadsCapabilityDOMTests/testThreadsLikeClicksOnlyTheConfirmedPostsControl',
    UI + '.ThreadsCapabilityDOMTests/testThreadsPostUsesOnlyThePublicHomeComposer',
    UI + '.ThreadsCapabilityDOMTests/testThreadsReplyFillsAndPostsOnlyInTheConfirmedComposer',
}
# Run each Watch sheet in a separate worker. Their approval timers
# would otherwise delay one another even when the host is idle.
# Session browsing and the workflow document can reuse a nonpersistent
# store. The search continuation has its own history and no WebKit page.
SESSION_UI = {
    UI + '.DesktopBrowserWindowTests/testSessionsRequestsAndOmnibar',
    UI + '.DesktopBrowserWindowTests/testSearchContinuationSeesAnArrivalDuringRanking',
    UI + '.WorkflowPromptTests/testChooseHowAPairedPhoneUsesOneTab',
    UI + '.WorkflowDocumentTests/testWebKitDemonstrationCompilesAndReplaysInTheSameDocument',
}
# Each passkey fixture owns a controller or sheet and disposable credentials.
# The cookie list uses synthetic rows in a separate window. Keep the hidden
# tab chooser and embedded approval timers on their existing workers.
PHONE_REVIEW_UI = {
    UI + '.CookieSettingsTests/testContinuousCookieRowsAndRestoration',
    UI + '.PasskeyBridgeTests/testCancellingPhonePasskeyClosesSheetAndCancelsWorker',
    UI + '.PasskeyBridgeTests/testConditionalPasskeyRequiresSelectionAndApprovalAndStopsAtHandoffEnd',
    UI + '.PasskeyBridgeTests/testDelegatedSignInUsesOnlyTheAuthorizedFrameAndBindsBothOrigins',
    UI + '.PasskeyBridgeTests/testOpenSheetClosesWhenThePageGoesAwayAndCancelPausesSaves',
    UI + '.PasskeyBridgeTests/testPageCreatesThenSignsInWithAVerifiablePasskey',
    UI + '.PasskeyBridgeTests/testPhonePasskeyRoundTrip',
    UI + '.PasskeyBridgeTests/testRelatedOriginPhoneSignInAndDelegatedFrameRecovery',
    # The write review owns its offscreen window and sheet, and shares nothing with the passkey cases.
    UI + '.WorkflowPromptTests/testWriteReviewWaitsForPresenceThenAsksOnWindowShownWithoutFocus',
}
# The chooser uses in-memory records and a separate sheet. It has
# no credentials or checkpoints in common with the destination review.
HISTORY_UI = {
    UI + '.PasskeyBridgeTests/testChooserOffersEachPasskeyAndReturnsTheCallersIndex',
    UI + '.DesktopBrowserWindowTests/testContinuousHistoryAndReturnToPlace',
    UI + '.WorkflowPromptTests/testChooseWhereToWatchBeforeReviewingTheTab',
}
# These fixtures can share a nonpersistent store. Each simulated site
# has a separate origin, and the picker owns its
# files. Keep provider readback off the element picker's critical path.
FIXTURE_UI = {
    # This chooser owns its window and keys independently of phone cancellation.
    UI + '.PasskeyBridgeTests/testConditionalGetFromHiddenTabWaitsForBothPhoneChoices',
    UI + '.ProviderWriteReadbackTests/testWriteReadbackRejectsAmbiguousSignals',
    UI + '.SocialCapabilityDOMTests/testRedditStopsWhenTheViewerOrTargetChangesAfterConfirmation',
    UI + '.WebFilePickerTests/testUnfocusableParentAndConcurrentRequestsAreDeclined',
    UI + '.WebFilePickerTests/testCancelThenAttachAndRevokeOnNavigation',
}
INDEPENDENT_UI = {
    # The history buttons navigate between two data URLs in their own view
    # on the same nonpersistent store as the simulated social pages.
    UI + '.HandoffSessionTests/testHistoryControlsFollowLocalHandoffAndSheetLifetime',
    # Keep all stateless PageConditionTests that load a document on the
    # same worker. Each gets a fresh navigation in one nonpersistent view.
    UI + '.PageConditionTests/testMatchBetweenPollsRequiresBothSelectorAndText',
    UI + '.PageConditionTests/testActionCanObserveAnOpenShadowRootInItsOwnWorld',
    UI + '.PageConditionTests/testRechecksUnobservedPropertiesAndReplacementDocument',
    UI + '.PageConditionTests/testInvalidSelectorAndInterruptedWait',
    UI + '.PageConditionTests/testScopedSnapshotResolvesLabelsOncePerDocumentAndClearsOldRefs',
    # Keep both Bluesky and all Substack cases with their process-local view.
    UI + '.SocialCapabilityDOMTests/testBlueskySearchFindsRowsWithoutTestIdentifiers',
    UI + '.SocialCapabilityDOMTests/testBlueskyNotificationsReadOnlyTheVisibleList',
    UI + '.SocialCapabilityDOMTests/testSubstackHomeRequiresOneSelectedFeed',
    UI + '.SocialCapabilityDOMTests/testSubstackComparesApprovedTextAcrossFillAndPost',
    UI + '.SocialCapabilityDOMTests/testSubstackRequiresFreshNotesWithTheApprovedText',
    UI + '.SocialCapabilityDOMTests/testSubstackPreservesDraftsAndRejectsAmbiguousQuotes',
    UI + '.CookieSettingsTests/testMatchingUsesDocumentedNamesAndUnambiguousDomainBoundaries',
    UI + '.CookieSettingsTests/testArchivePreservesFirstObservationAcrossProcessesAndResetsAfterRemoval',
    UI + '.CookieSettingsTests/testInspectCancelThenRemoveFromOnlyOneStore',
}

# These handoff controls use independent windows and checkpoint names.
# Both suggestions and the pasted link reuse the same nonpersistent store.
# Conditional sign-in without an offer owns a separate store and keys.
# Keep the verification page with the element picker.
HANDOFF_UI = {
    UI + '.HandoffLayoutTests/testOpenLinkLoadsAPastedSignInLinkInTheSameWindow',
    UI + '.PasskeyBridgeTests/testConditionalGetWithoutAnOfferSurfaceSettlesInsteadOfWaitingForever',
    UI + '.DesktopBrowserWindowTests/testCompactSuggestionsKeepTheKeyboardSelectionVisible',
    UI + '.DesktopBrowserWindowTests/testHistorySuggestionsArriveBeforeTheModelAndKeepTheSelection',
    UI + '.HandoffLayoutTests/testBackButtonAndClearNoticeStayWithinBoundsAtMinimumWidth',
    UI + '.HandoffLayoutTests/testFooterKeepsPageUsableAcrossWindowResizes',
    UI + '.HandoffLayoutTests/testFooterRemeasuresChangedContentAtTheSameWidth',
    UI + '.HandoffLayoutTests/testLongInstructionWrapsInsteadOfTruncating',
    UI + '.HandoffLayoutTests/testPasskeyNoticeKeepsTheAgentInstructionVisible',
    UI + '.HandoffLayoutTests/testPasskeyOfferKeepsReturnAndPhoneSharingSeparate',
    UI + '.HandoffLayoutTests/testReadOnlyWatchKeepsStopSharingVisibleAndRestoresHandoff',
    UI + '.HandoffLayoutTests/testVeryLongInstructionTakesTheArrangementThatShowsItWhole',
    UI + '.HandoffSessionTests/testCancelAndNativeCloseHideAndPreserveCancelledAcrossRegistrationRaces',
    UI + '.HandoffSessionTests/testClosingLinkEntryLeavesTheHandoffActiveAndRestoresShortcuts',
    UI + '.HandoffSessionTests/testCompletionBeforeRegistrationIsCachedAndHideCannotRewriteDone',
    UI + '.HandoffSessionTests/testReturnResolvesEveryWaiterAndKeepsTheActualWindow',
    UI + '.HandoffSessionTests/testTeardownReleasesPendingWaitersAndCannotBeginAnotherHandoff',
    UI + '.HandoffSessionTests/testWebAuthnBlockedNoticeSetsStateAndResetsOnNewHandoff',
    UI + '.WorkflowPromptTests/testChooseHowVaporUsesOneTab',
}
# The profile windows and the simulated social pages: every case of these suites that
# no other group names. None of them uses the element pickers' WebKit view.
WORKSPACE_UI = {UI + '.BrowserWorkspaceTests', UI + '.SocialCapabilityDOMTests'}

VIEW = 'VaporBrowserRemoteViewTests'
# Remote view classes that open no web view: they run everywhere.
VIEW_PURE = {'RemoteViewInputModelTests', 'RemoteViewStatePathTests', 'RemoteViewCodecTests'}
VIEW_PEER_CASE = VIEW + '.RemoteViewPeerTests/testWebKitInputChangesTheDecodedWebRTCFrame'
VIEW_WATCH_CASES = {
    VIEW + '.PhonePageTests/testWatchRequiresLocalApprovalAndStopsOnTheSameURLReplacement',
    VIEW + '.RemoteViewCodecTests/testWatchStatementsMatchRust',
    VIEW + '.RemoteViewCodecTests/testWatchRefusesAChangedSelectionAndConsumesAnInterruptedOpening',
    VIEW + '.RemoteViewCodecTests/testWatchVerifiesBothFingerprintsBeforeReadingOneKeyframe',
    VIEW + '.RemoteViewCodecTests/testWatchRejectsMissingConflictingAndSubstitutedFingerprints',
    VIEW + '.RemoteViewCodecTests/testWatchMediaTranscriptMatchesBothPackages',
    VIEW + '.ViewLabWatchTests/testFreshPulsesAndSignedPicturesCrossTheSameConnection',
    VIEW + '.ViewLabWatchTests/testRefusalConsumesTheOfferAndFramesRequireTheFirstPulse',
}
# Measurements and the second process they start: never in the required group.
VIEW_MEASURE = {'RemoteViewMeasurementTests', 'RemoteViewSecureInputChild'}
VIEW_SKIP_REASON = ('remote view web-view cases skipped: they open web views, override the key window, focus '
                    'password fields, and inject input, so they run only in this repository\'s CI '
                    '(VAPOR_VIEW_HOST_TESTS=1 set by the workflow, GITHUB_ACTIONS=true, RUNNER_ENVIRONMENT=github-hosted)')

def view_host_tests(environ):
    return (environ.get('VAPOR_VIEW_HOST_TESTS') == '1' and environ.get('GITHUB_ACTIONS') == 'true'
            and environ.get('RUNNER_ENVIRONMENT') == 'github-hosted')

def required_view_cases(cases, environ):
    """The remote view cases the required group runs: never the measurements; outside CI, only pure ones."""
    kept = [case for case in cases if case.split('.', 1)[1].split('/', 1)[0] not in VIEW_MEASURE]
    if not view_host_tests(environ):
        kept = [case for case in kept if case.split('.', 1)[1].split('/', 1)[0] in VIEW_PURE]
    if not kept:
        raise ValueError('No remote view cases left to run')
    return kept

def view_bridge(cases, environ):
    """Require the combined test and its helper only in the hosted remote view process."""
    if not view_host_tests(environ):
        if 'VAPOR_VIEW_LAB_BINDING' in environ or 'VAPOR_WATCH_LAB_BRIDGE' in environ:
            raise ValueError('Use swift test --filter RemoteViewCodecTests or ViewLabWatchTests for a local binding exercise')
        return {}
    if VIEW_PEER_CASE not in cases:
        raise ValueError('The hosted WebRTC test was not discovered')
    missing = VIEW_WATCH_CASES.difference(cases)
    if missing:
        raise ValueError('Missing watch or WebRTC binding tests: ' + ', '.join(sorted(missing)))
    path = Path(environ.get('VAPOR_VIEW_LAB_BRIDGE', ''))
    if not path.is_absolute() or path.name != 'view_lab' or not path.is_file() or not os.access(path, os.X_OK):
        raise ValueError('The hosted WebRTC test requires the pinned view_lab executable')
    if environ.get('VAPOR_VIEW_LAB_BINDING') != '1':
        raise ValueError('The hosted WebRTC test requires VAPOR_VIEW_LAB_BINDING=1')
    watch = Path(environ.get('VAPOR_WATCH_LAB_BRIDGE', ''))
    if watch != path.with_name('watch_lab') or not watch.is_file() or not os.access(watch, os.X_OK):
        raise ValueError('The hosted WebRTC test requires the pinned watch_lab executable beside view_lab')
    return {'VAPOR_VIEW_LAB_BRIDGE': str(path), 'VAPOR_VIEW_LAB_BINDING': '1', 'VAPOR_WATCH_LAB_BRIDGE': str(watch)}

def discover(text):
    groups = {name: [] for name in GROUPS}
    for case in filter(None, map(str.strip, text.splitlines())):
        if not IDENTIFIER.fullmatch(case):
            raise ValueError(f'Unsupported XCTest identifier: {case!r}; runner migration required')
        module = case.split('.', 1)[0]
        if module not in groups:
            raise ValueError(f'Unbudgeted test module: {module}')
        groups[module].append(case)
    for module, cases in groups.items():
        if not cases or len(cases) != len(set(cases)):
            raise ValueError(f'Missing or duplicate discovered cases in {module}')
    return groups

def bundle_for(active, module, package):
    active, package = active.resolve(), package.resolve()
    description = active / 'description.json'
    if description.is_file():
        candidates = []
        for product in json.loads(description.read_text())['builtTestProducts']:
            if Path(product['packagePath']).resolve() != package:
                raise ValueError('Foreign package in active build plan')
            binary = Path(product['binaryPath']).resolve()
            bundle = next((p for p in binary.parents if p.suffix == '.xctest'), None)
            if bundle is None or not bundle.is_relative_to(active) or not binary.is_file():
                raise ValueError('Missing test binary or product outside active build directory')
            candidates.append((product['productName'], bundle))
        matching = [bundle for name, bundle in candidates if name == module]
        if len(matching) == 1:
            return matching[0]
        if len(candidates) == 1:
            return candidates[0][1]  # SwiftPM's combined PackageTests bundle.
        raise ValueError('Ambiguous active test product')
    # Swift Build emits one named product per discovered module, in its active
    # --show-bin-path directory. Never search other .build caches for a fallback.
    bundle = active / (module + '.xctest')
    binary = bundle / 'Contents' / 'MacOS' / module
    if (not bundle.resolve().is_relative_to(active)
            or not binary.resolve().is_relative_to(active) or not binary.is_file()):
        raise ValueError(f'Missing active test product for {module}')
    return bundle

def partition(module, cases):
    if module == CORE:
        pinned = {FAULT_SIMULATION, LEDGER_SIMULATION, REPAIR_PROJECTION}
        if not pinned.issubset(cases):
            raise ValueError(f'Missing required core cases: {sorted(pinned.difference(cases))}')
        rest = [case for case in cases if case not in pinned]
        suites = {case.partition('/')[0] for case in rest}
        groups = (PRIVATE_CORE, CATALOG_CORE, OPERATION_CORE, HISTORY_CORE, LEDGER_CORE)
        assigned = set().union(*groups)
        if len(assigned) != sum(map(len, groups)):
            raise ValueError('Overlapping core XCTest suites')
        missing = assigned - suites
        if missing:
            raise ValueError(f'Missing independent core suites: {sorted(missing)}')
        original = [case for case in rest if case.partition('/')[0] not in assigned]
        if not original:
            raise ValueError('Missing original core XCTest cases')
        workers = [[case for case in rest if case.partition('/')[0] in group] for group in groups]
        workers[groups.index(CATALOG_CORE)].append(REPAIR_PROJECTION)
        workers[groups.index(LEDGER_CORE)].append(LEDGER_SIMULATION)
        return [original, [FAULT_SIMULATION], *workers]
    if module != UI:
        return [cases]
    groups = (INDEPENDENT_UI, WINDOW_UI, HISTORY_UI, FIXTURE_UI, SESSION_UI, HANDOFF_UI, PHONE_REVIEW_UI)
    assigned = set().union(*groups)
    if len(assigned) != sum(map(len, groups)):
        raise ValueError('Overlapping native XCTest cases')
    missing = assigned.difference(cases)
    if missing:
        raise ValueError(f'Missing independent native cases: {sorted(missing)}')
    rest = [case for case in cases if case not in assigned]
    workspaces = [case for case in rest if case.partition('/')[0] in WORKSPACE_UI]
    missing = WORKSPACE_UI - {case.partition('/')[0] for case in workspaces}
    if missing:
        raise ValueError(f'Missing workspace suites: {sorted(missing)}')
    original = [case for case in rest if case not in workspaces]
    # A second process loading the shared WKWebView pays the full cold start.
    # Keep pure clock tests here and require explicit placement for new pages.
    for case in original:
        if case.startswith(UI + '.PageConditionTests/') and case != (
            UI + '.PageConditionTests/testMinimumWaitSchedulesAProbeBeforeTheDeadline'
        ):
            raise ValueError(f'Assign the new page fixture to INDEPENDENT_UI: {case}')
    if not original:
        raise ValueError('Missing original native XCTest cases')
    # The three longest processes come first, so none of them starts last on a small runner.
    independent, *others = [[case for case in cases if case in group] for group in groups]
    return [original, independent, workspaces, *others]

def identities_ok(expected, output):
    events = [(f'{cls}/{method}', state) for cls, method, state in EVENT.findall(output)]
    started = Counter(case for case, state in events if state == 'started')
    passed = Counter(case for case, state in events if state == 'passed')
    return (len(events) == len(CASE_LINE.findall(output))
            and started == Counter(expected) and passed == Counter(expected)
            and not any(state in ('failed', 'skipped') for _, state in events))

def execution_ok(expected, output, returncode):
    counts = re.findall(r'Executed (\d+) tests?, with (\d+) failures?', output)
    return (returncode == 0 and identities_ok(expected, output)
            and bool(counts) and tuple(map(int, counts[-1])) == (len(expected), 0))

def verified_shards(cases, shards, results):
    return (len(shards) == len(results)
            and all(execution_ok(shard, output, code) for shard, (output, code, _) in zip(shards, results))
            and identities_ok(cases, '\n'.join(output for output, _, _ in results)))

def execute_shards(shards, xctest, bundle, runtime, timeout):
    """(output, exit code, ms from launch to exit) per process, in the order of the shards.

    At most one process per CPU runs at a time. More of them only slow one another, by an
    amount that differs from run to run."""
    def execute(cases):
        started = time.monotonic_ns()
        try:
            result = subprocess.run([xctest, '-XCTest', ','.join(cases), str(bundle)], env=runtime,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=False, timeout=timeout)
            output, code = result.stdout, result.returncode
        except subprocess.TimeoutExpired as error:
            partial = error.stdout or b''
            if isinstance(partial, bytes):
                partial = partial.decode(errors='replace')
            output, code = partial + f'\nXCTest timed out after {timeout} seconds.\n', None
        except OSError as error:
            output, code = f'Could not launch XCTest: {error}\n', None
        return output, code, (time.monotonic_ns() - started) / 1_000_000

    if len(shards) == 1:
        return [execute(shards[0])]
    with ThreadPoolExecutor(max_workers=min(len(shards), os.cpu_count() or 1)) as pool:
        return list(pool.map(execute, shards))

def qualifies(verified, elapsed, maximum):
    return verified and elapsed <= maximum

# One run of the same native code read 3.8 to 14.9 s on M1 runners, mostly because the whole
# runner was slow. The native group always runs three times: each test's fastest time is
# summed per process and the slowest process's sum is judged against native_ui_test_sum_ms.
# Process start and exit are judged apart, against native_ui_startup_ms: per run, the process
# with the most time outside its tests, and the fastest of the three. The core group is judged
# by its slowest process from launch to exit: the fastest start and exit of that process plus
# each of its tests' fastest time. It runs again only while that is over swift_test_ms, three
# times at most. Processes wait for a CPU before they start, so a whole run's clock is printed
# but not judged. A test failure in any run fails. The remote view group runs once: its results
# file describes one run, and three of its 270 s timeouts would outlast the job.
ATTEMPTS = 3
SUM_METRIC = 'native_ui_test_sum_ms'
STARTUP_METRIC = 'native_ui_startup_ms'
# A native XCTest process still running after this is ended as hung; the run then fails.
NATIVE_HANG_TIMEOUT_S = 30

def judge(runs, maximum):
    """runs: (verified, elapsedMs) per timed run. Every run must verify; the fastest must fit."""
    return bool(runs) and all(verified for verified, _ in runs) and qualifies(True, min(e for _, e in runs), maximum)

def retime(run_once, maximum, attempts=ATTEMPTS, always=False):
    """Run until a run fails or the attempts are spent; without `always`, also stop once
    the fastest run fits."""
    runs = []
    while len(runs) < attempts:
        runs.append(run_once())
        if not runs[-1][0] or (not always and judge(runs, maximum)):
            break
    return judge(runs, maximum), runs

def durations(output):
    """Each passed case's own duration in seconds, as XCTest reports it."""
    return {f'{cls}/{method}': float(seconds) for cls, method, seconds in DURATION.findall(output)}

def timing_summary(output):
    """Report where a worker spent its time even when it never reached the XCTest summary."""
    elapsed = durations(output)
    slow = sorted(elapsed.items(), key=lambda pair: -pair[1])[:3]
    live = set()
    for suite, method, event in EVENT.findall(output):
        name = f'{suite}/{method}'
        if event == 'started':
            live.add(name)
        else:
            live.discard(name)
    # A diagnostic only. The budget still includes startup and the last exit.
    return {'completed': len(elapsed), 'unfinished': sorted(live),
            'reportedTestSumMs': round(sum(elapsed.values()) * 1000),
            'slowestMs': [(name, round(seconds * 1000)) for name, seconds in slow]}

def fastest_sums(shards, runs):
    """runs: per run, per shard, {case: seconds}. For each process, the sum of each of its
    tests' fastest time across the runs, in ms."""
    if not runs:
        raise ValueError('No runs to judge')
    sums = []
    for index, shard in enumerate(shards):
        total = 0.0
        for case in shard:
            times = [run[index].get(case) for run in runs]
            if None in times:
                raise ValueError(f'No duration for {case}')
            total += min(times)
        sums.append(total * 1000)
    return sums

def per_test_fastest_sum(shards, runs):
    """The slowest process's sum of each of its tests' fastest time, in ms."""
    return round(max(fastest_sums(shards, runs)))

def outside_tests(shards, run, walls):
    """Per process, the ms from its launch to its exit that no test took: its start and exit."""
    return [wall - total for wall, total in zip(walls, fastest_sums(shards, [run]))]

def startup(shards, runs, walls):
    """walls: per run, per shard, ms from launch to exit. Per run, the process that took longest
    to start and exit; the fastest of the runs, in ms."""
    return round(min(max(outside_tests(shards, run, wall)) for run, wall in zip(runs, walls)))

def launch_to_exit(shards, runs, walls):
    """The slowest process, in ms: its fastest start and exit plus each of its tests' fastest time."""
    starts = zip(*(outside_tests(shards, run, wall) for run, wall in zip(runs, walls)))
    return round(max(total + min(start) for total, start in zip(fastest_sums(shards, runs), starts)))

def cpu_model():
    try:
        return subprocess.run(['sysctl', '-n', 'machdep.cpu.brand_string'], capture_output=True,
                              text=True, check=False).stdout.strip()
    except OSError:
        return ''

def runner_cpu(model, environ=os.environ):
    image = ' '.join(filter(None, (environ.get('ImageOS'), environ.get('ImageVersion'))))
    return f"Runner CPU: {model or 'unknown'} ({os.cpu_count()} logical CPUs)" + (f', image {image}' if image else '')

def limit_for(spec, model):
    """(limit, known): a budget with maxByCpu is judged by the runner's CPU model. `max` is the
    ceiling: no model's limit may exceed it, and an unknown model is judged against it."""
    by_cpu = spec.get('maxByCpu')
    if not by_cpu:
        return spec['max'], True
    if any(limit > spec['max'] for limit in by_cpu.values()):
        raise ValueError('a maxByCpu limit is above the budget\'s max')
    if model in by_cpu:
        return by_cpu[model], True
    return spec['max'], False

def main_push(environ):
    return environ.get('GITHUB_EVENT_NAME') == 'push' and environ.get('GITHUB_REF') == 'refs/heads/main'

def base_budgets(package, environ):
    """(budgets.json on a pull request's base branch, problem): (None, None) off a pull
    request, and (None, reason) when the base cannot be read."""
    base = environ.get('GITHUB_BASE_REF')
    if not base or environ.get('GITHUB_EVENT_NAME') != 'pull_request':
        return None, None
    try:
        subprocess.run(['git', '-C', str(package), 'fetch', '--quiet', '--depth', '1', 'origin', base],
                       check=True, capture_output=True, timeout=60)
        text = subprocess.run(['git', '-C', str(package), 'show', 'FETCH_HEAD:budgets.json'],
                              check=True, capture_output=True, text=True, timeout=60).stdout
        return json.loads(text)['budgets'], None
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        return None, type(error).__name__

def limits(spec):
    """Every limit of a budget: max, then each model's."""
    if spec is None:
        return {}
    return {'max': spec.get('max'), **spec.get('maxByCpu', {})}

def limit_changes(head, base):
    """One line per budget whose max or any model's limit differs from the base, naming
    every limit as base -> head."""
    if base is None:
        return []
    lines = []
    for metric in [*head, *(m for m in base if m not in head)]:
        before, after = limits(base.get(metric)), limits(head.get(metric))
        if before == after:
            continue
        keys = [*after, *(k for k in before if k not in after)]
        shown = ', '.join(f"{key} {before.get(key, 'none')} -> {after.get(key, 'none')}" for key in keys)
        lines.append(f'`{metric}` limits: {shown} ms')
    return lines

def checkpoint_files(output):
    """Each run must produce its own files, including on a reused walk directory."""
    files = {}
    for path in output.rglob('*.png'):
        if path.is_file() and not path.is_symlink():
            stat = path.stat()
            files[path.relative_to(output).as_posix()] = (stat.st_mtime_ns, stat.st_ino, stat.st_size)
    return files

def checkpoints(journeys, output, before):
    refs = [step['image'] for goal in journeys.values() for step in goal['steps'] if 'image' in step]
    declared = set(refs)
    fresh = {name: stamp for name, stamp in checkpoint_files(output).items() if before.get(name) != stamp}
    captured = {name for name, stamp in fresh.items() if stamp[-1] > 0}
    return {'distinctImages': len(declared), 'imageReferences': len(refs),
            'missing': sorted(declared - captured), 'unmapped': sorted(set(fresh) - declared)}

def run(package, active, test_list):
    groups = discover(test_list.read_text())
    budgets = json.loads((package/'budgets.json').read_text())['budgets']
    xctest = subprocess.check_output(['xcrun', '--find', 'xctest'], text=True).strip()
    # XCTest prints its environment on launch errors: only forward runtime paths.
    env = {key: os.environ[key] for key in ('PATH', 'HOME', 'TMPDIR', 'DEVELOPER_DIR', 'SDKROOT',
        'DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH', 'DYLD_FALLBACK_LIBRARY_PATH', 'VLINT_WALK_DIR',
        # The remote view's web-view cases run only with the workflow's own switch.
        'VAPOR_VIEW_HOST_TESTS', 'GITHUB_ACTIONS', 'RUNNER_ENVIRONMENT', 'VAPOR_VIEW_RESULTS') if key in os.environ}
    model = cpu_model()
    cpu = runner_cpu(model)
    print(cpu)
    base, problem = base_budgets(package, os.environ)
    rows, notes, all_ok = [], [], True
    if problem:
        note = f'The base branch budgets.json was not read ({problem}), so limit changes are not shown.'
        print(f'::warning title=Budget limits::{note}')
        notes.append(note)
    for change in limit_changes(budgets, base):
        print(f'::notice title=Budget limit changed::{change}')
        notes.append(change + '.')

    def resolve(metric):
        """(limit, refused) for this runner's model, with its notes and annotations."""
        refused = False
        try:
            maximum, known = limit_for(budgets[metric], model)
        except ValueError as error:
            maximum, known, refused = budgets[metric]['max'], True, True
            print(f'::error title=Budget table::`{metric}`: {error}')
            notes.append(f'`{metric}`: {error}.')
        if not known:
            add = f'Add "{model}" to maxByCpu for `{metric}` in budgets.json with a measured limit.'
            if main_push(os.environ):
                refused = True
                note = f'`{metric}` has no limit for CPU model {model or "unknown"!r} on main. {add}'
                print(f'::error title=Unknown runner CPU::{note}')
            else:
                note = (f'`{metric}` has no limit for CPU model {model or "unknown"!r}: judged against its '
                        f'ceiling, {maximum} ms. {add}')
                print(f'::warning title=Unknown runner CPU::{note}')
            notes.append(note)
        catches = budgets[metric].get('catchesByCpu', {}).get(model)
        if catches:
            notes.append(f'`{metric}` on {model}: {catches}')
        return maximum, refused

    for module, cases in groups.items():
        metric, runs, per_test, walls, ok = GROUPS[module], [], [], [], False
        maximum, refused = resolve(metric)
        summed = module == UI
        if summed:
            startup_limit, startup_refused = resolve(STARTUP_METRIC)
            refused = refused or startup_refused
        sum_ms = startup_ms = core_ms = None
        try:
            bundle = bundle_for(active, module, package)
            runtime = dict(env)
            for key in ('DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH'):
                runtime[key] = str(bundle.parent) + (':'+runtime[key] if runtime.get(key) else '')
            if module == VIEW:
                if not view_host_tests(os.environ):
                    print(VIEW_SKIP_REASON)
                cases = required_view_cases(cases, os.environ)
                runtime.update(view_bridge(cases, os.environ))
            shards = partition(module, cases)
            # Keep timing real work if a shard misses the budget, but terminate a hung XCTest.
            hang = NATIVE_HANG_TIMEOUT_S if summed else max(30, 3 * maximum / 1000)

            def run_once():
                capture = Path(runtime['VLINT_WALK_DIR']) if module == UI and runtime.get('VLINT_WALK_DIR') else None
                before = checkpoint_files(capture) if capture else {}
                # The span is the XCTest processes alone: build and discovery finished above.
                started = time.monotonic_ns()
                results = execute_shards(shards, xctest, bundle, runtime, timeout=hang)
                duration = time.monotonic_ns() - started
                elapsed = (duration + 999_999) // 1_000_000
                for output, _, _ in results:
                    print(output, end='')
                verified = verified_shards(cases, shards, results)
                record = {'module': module, 'attempt': len(runs) + 1, 'expectedCases': len(cases),
                          'shards': shards, 'executionVerified': verified, 'elapsedMs': elapsed}
                for number, (output, _, wall) in enumerate(results, start=1):
                    print(f'{module} process {number}: ' + json.dumps({**timing_summary(output), 'wallMs': round(wall)}))
                if capture:
                    journeys = json.loads((package/'vlint.journeys.json').read_text())['journeys']
                    images = checkpoints(journeys, capture, before)
                    record['checkpoints'] = images
                    if images['missing'] or images['unmapped']:
                        print(f"Native checkpoints disagree with vlint.journeys.json: {images}")
                        verified = False
                per_test.append([durations(output) for output, _, _ in results])
                walls.append([wall for _, _, wall in results])
                judged = elapsed
                if summed and verified:
                    record['startupMs'] = startup(shards, per_test[-1:], walls[-1:])
                if module == CORE and verified:
                    # The slowest process across the runs so far. Another run can only lower it.
                    judged = record['judgedMs'] = launch_to_exit(shards, per_test, walls)
                if not summed:
                    record.update(maximumMs=maximum, ok=qualifies(verified, judged, maximum))
                print(json.dumps(record, sort_keys=True))
                runs.append((verified, elapsed))
                return verified, judged

            if summed:
                retime(run_once, maximum, ATTEMPTS, always=True)
                # Judged only on three verified runs.
                if len(runs) == ATTEMPTS and all(verified for verified, _ in runs):
                    sum_ms = per_test_fastest_sum(shards, per_test)
                    startup_ms = startup(shards, per_test, walls)
                    print(json.dumps({'module': module, SUM_METRIC: sum_ms, STARTUP_METRIC: startup_ms,
                                      'limits': {SUM_METRIC: maximum, STARTUP_METRIC: startup_limit}},
                                     sort_keys=True))
                ok = sum_ms is not None and sum_ms <= maximum and startup_ms <= startup_limit
            elif module == CORE:
                ok, judged = retime(run_once, maximum, ATTEMPTS)
                core_ms = judged[-1][1]
            else:
                ok, _ = retime(run_once, maximum, 1)
            ok = ok and not refused
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            print(f'{module}: execution failed: {error}')
        all_ok = all_ok and ok  # Always run every required group, including after a failure.
        # A failed run's time is never shown as judged: it is never the judged one.
        clean = bool(runs) and all(v for v, _ in runs)
        readings = ', '.join(f"{e}{'' if v else ' (failed)'}" for v, e in runs) or 'none'
        status = lambda passed: 'PASS' if passed else 'FAIL'
        if summed:
            sum_ok = clean and sum_ms is not None and sum_ms <= maximum and not refused
            startup_ok = clean and startup_ms is not None and startup_ms <= startup_limit and not refused
            judged_sum = f'{sum_ms} ms' if sum_ms is not None else 'none'
            judged_startup = f'{startup_ms} ms' if startup_ms is not None else 'none'
            rows.append(f"| `{metric}` (slowest process, each test's fastest) | {judged_sum} | "
                        f"whole runs {readings} | {maximum} ms | {status(sum_ok)} |")
            rows.append(f"| `{STARTUP_METRIC}` (fastest run: longest start and exit of a process) | {judged_startup} | "
                        f"| {startup_limit} ms | {status(startup_ok)} |")
        elif module == CORE:
            judged_core = f'{core_ms} ms' if clean and core_ms is not None else 'none'
            rows.append(f"| `{metric}` (slowest process, launch to exit) | {judged_core} | "
                        f"whole runs {readings} | {maximum} ms | {status(ok)} |")
        else:
            fastest = f'{min(e for _, e in runs)} ms' if clean else 'none'
            rows.append(f"| `{metric}` | {fastest} | {readings} | {maximum} ms | {status(ok)} |")
    summary = '\n'.join(['### Required XCTest execution budgets', '', cpu, '', *[n + '\n' for n in notes],
        f'At most one test process per CPU runs at a time ({os.cpu_count() or 1} here). The core group\'s slowest '
        f'process, from launch to exit, is judged against `{GROUPS[CORE]}`; the group runs again, up to three '
        'times in all, while that is over the limit, and each test\'s fastest time counts. The native group '
        'always runs three times. The slowest process\'s sum of each test\'s fastest time is judged against '
        f'`{SUM_METRIC}`, and the longest start and exit of a process, in the fastest run, against '
        f'`{STARTUP_METRIC}`. A failed run fails its group.', '',
        '| Metric | Judged | Readings (ms) | Maximum | Status |', '| :--- | ---: | ---: | ---: | :---: |', *rows, ''])
    print(summary)
    if os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as output:
            output.write(summary + '\n')
    return 0 if all_ok else 1

if __name__ == '__main__':
    raise SystemExit(run(*(Path(value) for value in sys.argv[1:])))
