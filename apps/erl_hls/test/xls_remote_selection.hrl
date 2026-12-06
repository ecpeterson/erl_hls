%% The actor and its ordinary value helper share these wire and state declarations.
-record(value, {value = hls_type:zero() :: hls_nums:u32()}).
-record(cell, {value = hls_type:zero() :: hls_nums:u32()}).
