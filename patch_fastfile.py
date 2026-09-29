import re

with open("fastlane/Fastfile", "r") as f:
    content = f.read()

content = content.replace(
    'ipa: "../build/WARBLE.ipa"',
    'ipa: "build/WARBLE.ipa"'
)

with open("fastlane/Fastfile", "w") as f:
    f.write(content)
