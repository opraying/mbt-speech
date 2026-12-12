# /// script
# dependencies = ["numpy==2.3.5"]
# ///
"""Compare the dynamic program to enumerating every path in a tiny model."""

import unittest
from itertools import product

import numpy as np
from acoustic import log_probability


class AlignmentTest(unittest.TestCase):
    def test_all_paths(self):
        probs = np.array([[0.1, 0.6, 0.3], [0.5, 0.25, 0.25], [0.2, 0.45, 0.35]])
        totals = {}
        for path in product(range(3), repeat=3):
            labels = tuple(
                t for i, t in enumerate(path) if t and (not i or t != path[i - 1])
            )
            totals[labels] = totals.get(labels, 0) + np.prod(probs[range(3), path])
        self.assertAlmostEqual(sum(totals.values()), 1)
        for target, mass in totals.items():
            self.assertAlmostEqual(np.exp(log_probability(np.log(probs), target)), mass)
        self.assertEqual(log_probability(np.log(probs), [1, 1, 1]), -np.inf)


if __name__ == "__main__":
    unittest.main()
