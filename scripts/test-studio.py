#!/usr/bin/env python3
"""Run end-to-end Swift tests covering V1->V2 migration, DAG execution, branching, Film Studio recovery, 7 publishing connectors, analytics, and insights."""
from http.server import ThreadingHTTPServer
from pathlib import Path
import json
import os
import runpy
import shutil
import subprocess
import tempfile
import threading


def build_motion_parser(root, output, swiftc):
    """Build only MotionSwift's portable TSX parser, without the native renderer."""
    spec = subprocess.check_output(['xcodegen', 'dump', '--spec', root / 'project.yml', '--type', 'json'])
    package = json.loads(spec)['packages']['MotionSwift']
    tag = 'v' + package['exactVersion']
    checkout = root / 'build/DerivedData/SourcePackages/checkouts/MotionSwift'
    if not checkout.is_dir() or tag not in subprocess.check_output(
            ['git', '-C', checkout, 'tag', '--points-at', 'HEAD'], text=True).splitlines():
        checkout = output / 'MotionSwift'
        subprocess.run(['git', 'clone', '--depth', '1', '--branch', tag, package['url'], checkout], check=True)

    # The standalone swiftc build needs the same resource accessor as SwiftPM.
    sources = checkout / 'Sources'
    shutil.copytree(sources / 'MotionPortable/JavaScript', output / 'JavaScript')
    accessor = output / 'Bundle.swift'
    accessor.write_text('import Foundation\nextension Bundle { static let module = Bundle.main }\n')
    objects = []
    for module in ('MotionCore', 'MotionPortable'):
        files = sorted((sources / module).glob('*.swift'))
        if module == 'MotionPortable':
            files.append(accessor)
        obj = output / (module + '.o')
        subprocess.run([*swiftc, '-parse-as-library', '-package-name', 'MotionSwift', '-module-name', module,
                        '-emit-module', '-emit-object', '-whole-module-optimization', *files, '-o', obj], check=True)
        objects.append(obj)
    return objects


def run_tests(binary, temporary):
    command = [str(binary), temporary, '-FineTextEmptyWorkspace']
    env = os.environ.copy()
    fixture = env.get('FINETEXT_CLI_FLOWCY_FIXTURE')
    if not fixture:
        timeout = 240 if env.get('FINETEXT_CLI_FIXTURE') else 60
        subprocess.run(command, check=True, timeout=1200 if env.get('FINETEXT_RENDER_CLI') else timeout)
        return
    if not env.get('FINETEXT_CLI_FIXTURE'):
        raise ValueError("Set FINETEXT_CLI_FIXTURE to the signed CLI release directory")

    # Reuse Film Studio's provider fixture. Interrupt polling after the provider
    # accepts the video so resumption must use the original job.
    class Flowcy(runpy.run_path(fixture)['Flowcy']):
        def do_GET(self):
            if self.path == '/api/v1/jobs/video' and not self.server.interrupted:
                self.server.interrupted = True
                return self.respond({'error': 'expired'}, 401)
            super().do_GET()

    with ThreadingHTTPServer(('127.0.0.1', 0), Flowcy) as server:
        server.endpoint = f'http://127.0.0.1:{server.server_port}'
        server.submissions, server.denied = [], []
        server.paid = server.finished = True
        server.interrupted = server.interrupt_music = False
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            subprocess.run(command, check=True, timeout=240,
                           env=dict(env, FINETEXT_CLI_LOOPBACK=server.endpoint))
            assert server.interrupted and len(server.submissions) == 4, server.submissions
        finally:
            server.shutdown()


root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='finetext-studio-tests-') as temporary:
    binary = Path(temporary) / 'studio_tests'
    for localization in (root / 'FineText/Localization').glob('*.lproj'):
        shutil.copytree(localization, Path(temporary) / localization.name)
    sources = [
        'FineText/Localization/LocalizableKey.swift',
        'FineText/Models.swift',
        'FineText/Persistence.swift',
        'FineText/Services/HistoryStore.swift',
        'FineText/Services/OpenAIClient.swift',
        'FineText/Services/GenerationNotifier.swift',
        'FineText/Services/GenerationUsage.swift',
        'FineText/Services/PresetTemplate.swift',
        'FineText/Services/Presets.swift',
        'FineText/Services/GrammarMarkup.swift',
        'FineText/Services/DraftMarkdown.swift',
        'FineText/Views/Drafts/RichDraftEditorView.swift',
        'FineText/Views/Drafts/DraftBlocks.swift',
        'FineText/Views/Drafts/DraftResearch.swift',
        'FineText/Views/Drafts/DraftResearchBlock.swift',
        'FineText/Views/Drafts/DraftMediaGeneration.swift',
        'FineText/Services/DraftMediaStore.swift',
        'FineText/Services/DraftAutosave.swift',
        'FineText/Views/LazyMenu.swift',
        'FineText/Views/Published/PostPoints.swift',
        'FineText/Views/Drafts/DraftReferenceEditor.swift',
        'FineText/Models/ContentDraft.swift',
        'FineText/Models/DraftFolder.swift',
        'FineText/Models/DraftReference.swift',
        'FineText/Models/DraftVersion.swift',
        'FineText/Models/DraftImage.swift',
        'FineText/Models/DraftStatistics.swift',
        'FineText/Models/DraftEditing.swift',
        'FineText/Models/TextDiff.swift',
        'FineText/Models/AgentChatSession.swift',
        'FineText/Models/Preferences.swift',
        'FineText/Models/FlowPlatform.swift',
        'FineText/Models/Workflow.swift',
        'FineText/Models/WorkflowVersion.swift',
        'FineText/Models/PostContent.swift',
        'FineText/Models/WorkflowRun.swift',
        'FineText/Models/StepResult.swift',
        'FineText/Models/ResearchReference.swift',
        'FineText/Models/MediaAsset.swift',
        'FineText/Models/PlatformComposition.swift',
        'FineText/Models/PublishingAccount.swift',
        'FineText/Models/PublicationAttempt.swift',
        'FineText/Models/PublishedPost.swift',
        'FineText/Models/MetricSnapshot.swift',
        'FineText/Models/InsightReport.swift',
        'FineText/Models/StudioPersistence.swift',
        'FineText/Models/WhatsNewFeature.swift',
        'FineText/Services/CloudSync.swift',
        'FineText/Services/Workflow/StarterFlows.swift',
        'FineText/Services/Workflow/WorkflowGraphValidator.swift',
        'FineText/Services/Workflow/WorkflowExecutionEngine.swift',
        'FineText/Services/Workflow/FlowExplainer.swift',
        'FineText/Services/Research/ResearchService.swift',
        'FineText/Services/Research/EvidenceClient.swift',
        'FineText/Services/FlowcyEndpoint.swift',
        'FineText/Services/FilmStudio/FilmStudioComposition.swift',
        'FineText/Services/FilmStudio/FilmSoundtrack.swift',
        'FineText/Services/FilmStudio/MotionDesignSession.swift',
        'FineText/Services/FilmStudio/MotionFiles.swift',
        'FineText/Services/FilmStudio/MotionSections.swift',
        'FineText/Services/FilmStudio/FilmContactSheet.swift',
        'FineText/Services/FilmStudio/VideoTranslation.swift',
        'FineText/Services/FilmStudio/FilmStudioCLI.swift',
        'FineText/Services/FilmStudio/FilmStudioTransport.swift',
        'FineText/Services/FilmStudio/FilmStudioClient.swift',
        'FineText/Services/FilmStudio/VideoRenderTurn.swift',
        'FineText/Services/Publishing/FlowcyBlog.swift',
        'FineText/Services/Publishing/PublishingConnector.swift',
        'FineText/Services/Publishing/PostServer.swift',
        'FineText/Services/Publishing/SocialOAuthService.swift',
        'FineText/Services/Publishing/X/XPublishingConnector.swift',
        'FineText/Services/Publishing/Threads/ThreadsPublishingConnector.swift',
        'FineText/Services/Publishing/Instagram/InstagramPublishingConnector.swift',
        'FineText/Services/Publishing/Facebook/FacebookPublishingConnector.swift',
        'FineText/Services/Publishing/LinkedIn/LinkedInPublishingConnector.swift',
        'FineText/Services/Publishing/LinkedIn/LinkedInMediaUpload.swift',
        'FineText/Services/Publishing/YouTube/YouTubePublishingConnector.swift',
        'FineText/Services/Publishing/TikTok/TikTokPublishingConnector.swift',
        'FineText/Services/Publishing/Medium/MediumPublishingConnector.swift',
        'FineText/Services/Publishing/Email/EmailDeliveryService.swift',
        'FineText/Services/Publishing/Gmail/GmailPublishingConnector.swift',
        'FineText/Services/Publishing/Outlook/OutlookPublishingConnector.swift',
        'FineText/Services/PerformanceTracking/PerformanceTrackingService.swift',
        'FineText/Services/Insights/InsightsAgentService.swift',
        'FineText/Services/Insights/InsightQuery.swift',
        'FineText/Services/Insights/InsightDashboardStore.swift',
        'FineText/Services/Insights/InsightPresets.swift',
        'FineText/Services/Insights/PostReport.swift',
        'FineText/Services/Insights/DraftReport.swift',
        'FineText/Services/Insights/ReportPDFRenderer.swift',
        'FineText/Services/Agent/AgentActivity.swift',
        'FineText/Services/Agent/FilmPreview.swift',
        'FineText/Services/Agent/AgentUISpec.swift',
        'scripts/tests/FlowcyStreamTests.swift',
        'scripts/tests/VideoTranslationTests.swift',
        'scripts/tests/MotionDesignTests.swift',
        'scripts/tests/SoundtrackTests.swift',
        'scripts/tests/FilmLockTests.swift',
        'scripts/tests/PostContentTests.swift',
        'scripts/tests/FlowExplainerTests.swift',
        'scripts/tests/GenerationNoticeTests.swift',
        'scripts/tests/DraftImprovementTests.swift',
        'scripts/tests/DraftSyncTests.swift',
        'scripts/tests/DraftFolderTests.swift',
        'scripts/tests/DraftBlockTests.swift',
        'scripts/tests/DraftAutosaveTests.swift',
        'scripts/tests/DraftStatisticsTests.swift',
        'scripts/tests/AgentPlatformTests.swift',
        'scripts/tests/InsightDashboardTests.swift',
        'scripts/tests/PostReportTests.swift',
        'scripts/tests/LinkedInPublishingTests.swift',
        'scripts/tests/MediumPublishingTests.swift',
        'scripts/tests/StudioWorkflowTests.swift',
    ]
    swiftc = ['swiftc', '-swift-version', '6', '-strict-concurrency=complete',
              '-module-cache-path', Path(temporary) / 'module-cache', '-I', temporary]
    objects = build_motion_parser(root, Path(temporary), swiftc)
    subprocess.run([*swiftc, *[root / source for source in sources], *objects, '-o', binary], check=True)
    run_tests(binary, temporary)
