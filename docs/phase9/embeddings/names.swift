// Counts how many names have at least one token in the English word embedding vocabulary. Prints counts only.
import Foundation; import NaturalLanguage
let we = NLEmbedding.wordEmbedding(for: .english)!
var total = 0, withWord = 0
while let line = readLine() {
  total += 1
  let base = (line as NSString).deletingPathExtension.lowercased()
  let toks = base.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 3 }
  if toks.contains(where: { we.contains($0) }) { withWord += 1 }
}
print("names \(total), with >=1 dictionary word \(withWord) (\(withWord*100/max(total,1))%)")
