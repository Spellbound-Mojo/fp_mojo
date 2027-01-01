# error: invalid call to 'fill'
from fp.functions import pipeline
from std.collections import Deque,LinkedList,StringDict
from owned_fill_support import Box
def main():
    _=pipeline(Dict[String,Int]()).values().fill(Box(1))
