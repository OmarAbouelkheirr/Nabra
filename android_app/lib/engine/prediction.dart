class Candidate {
  const Candidate(this.name, this.score);
  final String name;
  final double score;
}

class Prediction {
  const Prediction({
    required this.reciterName,
    required this.isKnown,
    required this.rankingScore,
    required this.threshold,
    required this.top,
    required this.originalDurationSec,
    required this.usedStartSec,
    required this.usedDurationSec,
    required this.elapsedMs,
    this.windowCount = 1,
    this.windowMode = 'single_window',
  });

  final String reciterName;
  final bool isKnown;
  final double rankingScore;
  final double threshold;
  final List<Candidate> top;
  final double originalDurationSec;
  final double usedStartSec;
  final double usedDurationSec;
  final int elapsedMs;
  final int windowCount;
  final String windowMode;
}
