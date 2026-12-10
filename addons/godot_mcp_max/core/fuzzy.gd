@tool
extends RefCounted
## Fuzzy path matching for search_files.
##
## The characters of the query must appear in the path in order (case is
## ignored). Among all ways to place them, the best score wins:
## - every matched character scores SCORE_MATCH,
## - a character at the start of a word (start of the path, after "/", "_",
##   "-", "." or a space, a lower-to-upper case change, or a letter-to-digit
##   change) gets BONUS_WORD_START,
## - a character inside the file name (after the last "/") gets
##   BONUS_FILE_NAME,
## - a character right after the previous matched one gets the larger of
##   BONUS_CONSECUTIVE and the word-start bonus of the run it continues,
## - every gap between two matched characters costs PENALTY_GAP.

const SCORE_MATCH: int = 1
const BONUS_WORD_START: int = 8
const BONUS_FILE_NAME: int = 4
const BONUS_CONSECUTIVE: int = 5
const PENALTY_GAP: int = 3

const _NO_MATCH: int = -(1 << 40)
const _SEPARATORS: String = "/_-. "


## Returns the score of query against path, or -1 when the characters of the
## query do not all appear in order. Scores of matches are at least 1.
static func score(query: String, path: String) -> int:
	var q: String = query.to_lower()
	var p: String = path.to_lower()
	var n: int = q.length()
	var m: int = p.length()
	if n == 0 or n > m:
		return -1
	var name_start: int = path.rfind("/") + 1
	var char_bonus: PackedInt32Array = PackedInt32Array()
	char_bonus.resize(m)
	var word_bonus: PackedInt32Array = PackedInt32Array()
	word_bonus.resize(m)
	for j: int in m:
		var wb: int = BONUS_WORD_START if _is_word_start(path, j) else 0
		word_bonus[j] = wb
		char_bonus[j] = SCORE_MATCH + wb + (BONUS_FILE_NAME if j >= name_start else 0)

	# prev[j]: best score with query[i-1] placed at j; prev_run[j]: the
	# word-start bonus of the run of consecutive matches ending at j.
	var prev: PackedInt64Array = PackedInt64Array()
	prev.resize(m)
	var prev_run: PackedInt32Array = PackedInt32Array()
	prev_run.resize(m)
	var cur: PackedInt64Array = PackedInt64Array()
	cur.resize(m)
	var cur_run: PackedInt32Array = PackedInt32Array()
	cur_run.resize(m)
	for j: int in m:
		if p[j] == q[0]:
			prev[j] = char_bonus[j]
			prev_run[j] = word_bonus[j]
		else:
			prev[j] = _NO_MATCH
	for i: int in range(1, n):
		var qc: String = q[i]
		# Best prev[k] for k <= j - 2, maintained while j advances.
		var best_before: int = _NO_MATCH
		for j: int in m:
			if j >= 2 and prev[j - 2] > best_before:
				best_before = prev[j - 2]
			cur[j] = _NO_MATCH
			if j < i or p[j] != qc:
				continue
			var best: int = _NO_MATCH
			var run: int = word_bonus[j]
			if prev[j - 1] > _NO_MATCH:
				var bonus: int = maxi(BONUS_CONSECUTIVE, prev_run[j - 1])
				best = prev[j - 1] + SCORE_MATCH + (BONUS_FILE_NAME if j >= name_start else 0) + bonus
				run = maxi(prev_run[j - 1], word_bonus[j])
			if best_before > _NO_MATCH:
				var gapped: int = best_before - PENALTY_GAP + char_bonus[j]
				if gapped > best:
					best = gapped
					run = word_bonus[j]
			cur[j] = best
			cur_run[j] = run
		var swap: PackedInt64Array = prev
		prev = cur
		cur = swap
		var swap_run: PackedInt32Array = prev_run
		prev_run = cur_run
		cur_run = swap_run
	var result: int = _NO_MATCH
	for j: int in m:
		if prev[j] > result:
			result = prev[j]
	if result <= _NO_MATCH:
		return -1
	return maxi(result, 1)


static func _is_word_start(path: String, j: int) -> bool:
	if j == 0:
		return true
	var before: String = path[j - 1]
	var c: String = path[j]
	if _SEPARATORS.contains(before):
		return true
	if before == before.to_lower() and before != before.to_upper() and c == c.to_upper() and c != c.to_lower():
		return true
	return before.is_valid_identifier() and not before.is_valid_int() and c.is_valid_int()
