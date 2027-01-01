"""Early termination values: `Break` or `Continue`, stored in place."""

from fp.adt.protocols import Cases, Data, Value
from fp.adt.data import Choice


@fieldwise_init
struct Break[T: Movable & Deinitable](Movable, Copyable where conforms_to(T, Copyable)):
    """Stop a `fold_until` with a value.

    Parameters:
        T: The value's type.
    """
    var value: Self.T
    """The value."""

    def into_payload(deinit self) -> Self.T:
        """Consume the constructor and return its value.

        Returns:
            The value, moved out.
        """
        return self.value^


@fieldwise_init
struct Continue[T: Movable & Deinitable](Movable, Copyable where conforms_to(T, Copyable)):
    """Continue a `fold_until` with the next accumulator.

    It stays distinct from `Break` even when the two payload types are equal.

    Parameters:
        T: The accumulator's type.
    """
    var value: Self.T
    """The accumulator."""

    def into_payload(deinit self) -> Self.T:
        """Consume the constructor and return its value.

        Returns:
            The value, moved out.
        """
        return self.value^


trait _ControlShape(Data):
    comptime BreakValue: Movable & Deinitable
    comptime ContinueValue: Movable & Deinitable


struct _ControlCases[B: Movable & Deinitable, C: Movable & Deinitable](_ControlShape):
    """ControlFlow's data type: its two constructors, neither recursive."""
    comptime Layer[R: Value] = Cases[Break[Self.B], Continue[Self.C]]
    comptime BreakValue = Self.B
    comptime ContinueValue = Self.C


comptime ControlFlow[B: Movable & Deinitable, C: Movable & Deinitable] = Choice[_ControlCases[B, C]]
"""`Break[B]` or `Continue[C]`, stored in place: the outcome of a `fold_until` step.

A `Choice` of the two constructors: a step returns `Break(value)` or
`Continue(value)`, and the outcome is read with `isa`, indexing, the consuming
`unwrap`, or `fp.match`.

Examples:
    ```mojo
    def validate(var entries: List[Entry]) -> Checked:
        return fp.match(fold_until(entries^, Config(0, 0), record),
            lambda (stop: Break[ConfigError]) -> Checked: Err(stop.value.copy()),
            lambda (done: Continue[Config]) -> Checked: complete(done.value))
    ```

See also:
    `docs/examples/config_parser.mojo`

Parameters:
    B: The type a fold stops with.
    C: The accumulator type.
"""
