#!/usr/bin/env python3
"""Run end-to-end Swift tests covering V1->V2 migration, DAG execution, branching, Film Studio recovery, 7 publishing connectors, analytics, and insights."""
from http.server import ThreadingHTTPServer
from pathlib import Path
import os
import runpy
import subprocess
import tempfile
import threading


def run_tests(binary, temporary):
    command = [str(binary), temporary]
    env = os.environ.copy()
    fixture = env.get('FINETEXT_CLI_FLOWCY_FIXTURE')
    if not fixture:
        subprocess.run(command, check=True, timeout=240 if env.get('FINETEXT_CLI_FIXTURE') else 60)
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
    sources = [
        'FineText/Localization/LocalizableKey.swift',
        'FineText/Models.swift',
        'FineText/Persistence.swift',
        'FineText/Services/HistoryStore.swift',
        'FineText/Services/OpenAIClient.swift',
        'FineText/Services/GenerationUsage.swift',
        'FineText/Services/PresetTemplate.swift',
        'FineText/Services/Presets.swift',
        'FineText/Services/GrammarMarkup.swift',
        'FineText/Services/DraftMarkdown.swift',
        'FineText/Views/Drafts/RichDraftEditorView.swift',
        'FineText/Models/ContentDraft.swift',
        'FineText/Models/Workflow.swift',
        'FineText/Models/WorkflowVersion.swift',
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
        'FineText/Services/Workflow/StarterFlows.swift',
        'FineText/Services/Workflow/WorkflowGraphValidator.swift',
        'FineText/Services/Workflow/WorkflowExecutionEngine.swift',
        'FineText/Services/Research/ResearchService.swift',
        'FineText/Services/Research/EvidenceClient.swift',
        'FineText/Services/FlowcyEndpoint.swift',
        'FineText/Services/FilmStudio/FilmStudioComposition.swift',
        'FineText/Services/FilmStudio/FilmStudioCLI.swift',
        'FineText/Services/FilmStudio/FilmStudioTransport.swift',
        'FineText/Services/FilmStudio/FilmStudioClient.swift',
        'FineText/Services/Publishing/PublishingConnector.swift',
        'FineText/Services/Publishing/SocialOAuthService.swift',
        'FineText/Services/Publishing/X/XPublishingConnector.swift',
        'FineText/Services/Publishing/Threads/ThreadsPublishingConnector.swift',
        'FineText/Services/Publishing/Instagram/InstagramPublishingConnector.swift',
        'FineText/Services/Publishing/Facebook/FacebookPublishingConnector.swift',
        'FineText/Services/Publishing/LinkedIn/LinkedInPublishingConnector.swift',
        'FineText/Services/Publishing/YouTube/YouTubePublishingConnector.swift',
        'FineText/Services/Publishing/TikTok/TikTokPublishingConnector.swift',
        'FineText/Services/Publishing/Email/EmailDeliveryService.swift',
        'FineText/Services/Publishing/Gmail/GmailPublishingConnector.swift',
        'FineText/Services/Publishing/Outlook/OutlookPublishingConnector.swift',
        'FineText/Services/PerformanceTracking/PerformanceTrackingService.swift',
        'FineText/Services/Insights/InsightsAgentService.swift',
        'FineText/Services/Agent/AgentActivity.swift',
        'FineText/Services/Agent/AgentUISpec.swift',
        'scripts/tests/StudioWorkflowTests.swift',
    ]
    subprocess.run([
        'swiftc', '-swift-version', '6', '-strict-concurrency=complete',
        '-module-cache-path', str(Path(temporary) / 'module-cache'),
        *[str(root / source) for source in sources],
        '-o', str(binary),
    ], check=True)
    run_tests(binary, temporary)
