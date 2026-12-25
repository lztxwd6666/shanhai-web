///|
#derive(@json.ToJson)
struct Receipt {
  kind : String
  data : String
  id : String
}

///|
#derive(@json.ToJson)
struct Report {
  events : Array[Receipt]
  update : Json
}

///|
suberror GuestInputError {
  SeedLength(Int32)
  ChunkLength(Int32)
  IncompleteResponse
}

///|
async fn read_size() -> Int32 {
  let prefix = @stdio.stdin.read_exactly(2)
  prefix[0].to_int() * 256 + prefix[1].to_int()
}

///|
/// The host owns HTTP framing. A zero-sized record confirms body completion;
/// each other record contains the next bounded chunk of decoded body bytes.
async fn read_chunk(limit : Int32) -> Bytes? {
  let size = read_size()
  if size == 0 {
    return None
  }
  guard size <= limit && size <= 16 else {
    raise GuestInputError::ChunkLength(size)
  }
  Some(@stdio.stdin.read_exactly(size))
}

///|
async fn main {
  let size = read_size()
  guard size <= 64 else { raise GuestInputError::SeedLength(size) }
  let seed = if size == 0 {
    ""
  } else {
    @utf8.decode(@stdio.stdin.read_exactly(size))
  }
  let events : Array[Receipt] = []
  let (end, update) = @sse.consume_client_events_with_cursor(
    read=read_chunk,
    on_event=event => {
      events.push({ kind: event.kind, data: event.data, id: event.id, })
      true
    },
    max_bytes=256,
    max_buffer_bytes=128,
    initial_id=seed,
  )
  guard end is @sse.EndOfInput else {
    raise GuestInputError::IncompleteResponse
  }
  // Keep the distinction explicit at the process boundary: an absent
  // update is JSON null, whereas an ID reset is the empty JSON string.
  let cursor_json : Json = match update {
    Some(id) => Json::string(id)
    None => Json::null()
  }
  let report : Report = { events, update: cursor_json, }
  @stdio.stdout.text.write_string(@json.to_json(report).stringify() + "\n")
}
