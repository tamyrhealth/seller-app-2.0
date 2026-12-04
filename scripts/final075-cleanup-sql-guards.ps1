# Shared fail-closed scan for hosted ops cleanup SQL. Do not weaken these patterns.
function Assert-Final075CleanupSqlText {
  param([Parameter(Mandatory = $true)][string]$Text)
  foreach ($bad in @(
    '(?i)DROP\s+TABLE', '(?i)DROP\s+SCHEMA', '(?i)\bTRUNCATE\b',
    '(?i)CREATE\s+EVENT\s+TRIGGER', 'vkdoosnksmezigdrqsxx', '(?i)wac_activation\.sql'
  )) {
    if ($Text -match $bad) { throw "Refuse: cleanup SQL matches $bad" }
  }
  if ($Text -notmatch '(?i)\bBEGIN\s*;' -or $Text -notmatch '(?i)\bCOMMIT\s*;') {
    throw 'Refuse: cleanup must be one transaction'
  }
}
