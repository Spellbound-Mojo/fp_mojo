# error: 'task' abandoned without being explicitly destroyed
from fp.effects import CancellationToken
from fp.effects._async.kernel import Task, Sleep


def main():
    var task = Task(Sleep[Int](0), CancellationToken())
    _ = task.tick()
