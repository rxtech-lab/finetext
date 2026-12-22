#!/usr/bin/env python3
"""Run end-to-end Swift tests covering V1->V2 migration, DAG execution, branching, Film Studio recovery, 7 publishing connectors, analytics, and insights."""
from pathlib import Path
import subprocess
import tempfile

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
        'FineText/Services/FilmStudio/FilmStudioComposition.swift',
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
    subprocess.run([str(binary), temporary], check=True, timeout=60)
