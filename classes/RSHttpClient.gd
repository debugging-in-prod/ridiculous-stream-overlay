extends Node
class_name RSHttpClient

## Small HTTP helper: one HTTPRequest per call, so calls can overlap, freed when
## the answer is in. `await request(...)` always returns a Response, never null;
## a request that could not be started has result != RESULT_SUCCESS and code 0.

## result: HTTPRequest.Result. code: HTTP status, 0 without an answer.
class Response extends RefCounted:
	var result: int = HTTPRequest.RESULT_CANT_CONNECT
	var code: int = 0
	var headers := PackedStringArray()
	var body := PackedByteArray()

const DEFAULT_TIMEOUT_S := 30.0


## `follow_redirects` false: a redirect counts as a failure, so headers (a
## bearer token) are never sent on to another address.
func request(
			url: String,
			method: HTTPClient.Method = HTTPClient.METHOD_GET,
			headers: PackedStringArray = PackedStringArray(),
			body: String = "",
			follow_redirects: bool = true,
			timeout_s: float = DEFAULT_TIMEOUT_S
		) -> Response:
	var out := Response.new()
	var http := HTTPRequest.new()
	http.use_threads = true
	http.timeout = timeout_s
	if not follow_redirects:
		http.max_redirects = 0
	add_child(http)
	var err: Error = http.request(url, headers, method, body)
	if err != OK:
		http.queue_free()
		return out
	var answer: Array = await http.request_completed
	out.result = answer[0]
	out.code = answer[1]
	out.headers = answer[2]
	out.body = answer[3]
	http.queue_free()
	return out
