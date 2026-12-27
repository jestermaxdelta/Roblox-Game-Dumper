import io
import unittest
from rights.check import review, FIELDS


class InventoryTests(unittest.TestCase):
    def read(self, *rows):
        return review(io.StringIO("\n".join([",".join(FIELDS), *rows])))

    def test_approval_requires_evidence(self):
        self.assertEqual(self.read("a,Owner,Original,ref1,approved",
                                   "b,Owner,Unknown,ref2,approved",
                                   "c,Owner,Original,,approved",
                                   "d,Owner,Original,ref4,review"),
                         [(2, True), (3, False), (4, False), (5, False)])

    def test_fail_closed(self):
        for rows in [[], ["a,b"], ["a,b,c,d,approved", "A,b,c,d,review"]]:
            with self.assertRaises(ValueError):
                self.read(*rows)
