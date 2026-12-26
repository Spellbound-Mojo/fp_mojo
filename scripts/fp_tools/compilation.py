"""The focused cold-build profile shared by compilation and comparison tools."""
from dataclasses import asdict, dataclass

from .cases import CompileCase, audit_case, execute_case


@dataclass(frozen=True)
class FocusedCompilation:
    threads: int = 2
    timeout: int = 180
    memory_mib: int = 4096

    def __post_init__(self):
        if any(type(v) is not int or v <= 0 for v in (self.threads, self.timeout, self.memory_mib)):
            raise ValueError('Compilation budgets must be positive integers')
        if self.timeout > 180 or self.memory_mib > 4096 or self.threads > 2:
            raise ValueError('This focused profile is capped at 180 seconds, 4096 MiB and two compiler threads')

    def case(self, source, level, **options):
        return CompileCase.from_source(source, level, compiler_threads=self.threads,
            compile_timeout=self.timeout, memory_limit_bytes=self.memory_mib * 1024**2,
            measured=True, cold_cache=True, werror=True, **options)


def observe(case, binary, prefix, folder):
    """Compile, smoke-test and independently audit a single observation."""
    result = execute_case(case, binary, prefix)
    return dict(specification=asdict(case), **result,
                audit_failures=audit_case(case, result, binary, folder=folder),
                file_bytes=binary.stat().st_size if binary.is_file() else None)
