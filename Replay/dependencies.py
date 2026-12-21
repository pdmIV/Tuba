"""Provision the JVM reference tools in the ignored build directory, never the app."""
from pathlib import Path
from hashlib import sha256
import urllib.request

LOCK = """org.jetbrains.kotlin:kotlin-serialization-compiler-plugin:2.2.21 4746efacb8fac4239691908f239122bd0120558adc5fd21bfab209f27606b3bd
org.json:json:20250517 3ea61b2a06e31edf1c91134fe9106b0ebb16628be169f3db75bc7a2b06b45796
org.jetbrains:annotations:13.0 ace2a10dc8e2d5fd34925ecac03e4988b2c0f851650c94b8cef49ba1bd111478
com.google.code.gson:gson:2.12.1 ebee13d5fb7477cd7f1cc010e0c356df8ca80709715248da97f79e35ccb4fbec
com.ibm.icu:icu4j:77.1 b3640b9f416a4411fd33c59abbeea8fd57d024c23e1819bf9673220a97499fe3
org.jetbrains.kotlin:kotlin-compiler:2.2.21 0885d5546e3a18d8509ae99aaf735decc7b88e0c33fc0287b5f74bc085a7cff5
org.jetbrains.kotlin:kotlin-reflect:2.2.21 44380abf37d245ce5c0f294f43512d1c39a59642bfa463922c74e96877cf49f8
org.jetbrains.kotlin:kotlin-script-runtime:2.2.21 2b1519b427b514d1536c1b425674b03fe914af637924028e9959c6625442df51
org.jetbrains.kotlin:kotlin-stdlib:2.2.21 6558a3d233da56a20934b32159f9db5f86ed5816ef098f78a2c223dc6abb79dd
org.jetbrains.kotlinx:kotlinx-coroutines-core-jvm:1.8.0 9860906a1937490bf5f3b06d2f0e10ef451e65b95b269f22daf68a3d1f5065c5
org.jetbrains.kotlinx:kotlinx-coroutines-test-jvm:1.8.0 1535cc1f43235d8566f8d5bc6d1c11f0704117e4e563f2ece7e6aa3e68695f20
org.jetbrains.kotlinx:kotlinx-serialization-core-jvm:1.8.1 3565b6d4d789bf70683c45566944287fc1d8dc75c23d98bd87d01059cc76f2b3
org.jetbrains.kotlinx:kotlinx-serialization-json-jvm:1.8.1 8769e5647557e3700919c32d508f5c5dad53c5d8234cd10846354fbcff14aa24
junit:junit:4.13.2 8e495b634469d64fb8acfa3495a065cbacc8a0fff55ce1e31007be4c16dc57d3
org.hamcrest:hamcrest-core:1.3 66fdef91e9739348df7a096aa384a5685f4e875584cce89386a7a47251c4d8e9
com.google.truth:truth:1.4.4 52c86cddadc31bc8457c1e15689fc6b75e2e97ce2a83d8b54b795d556d489f8c
com.google.guava:guava:33.4.0-jre b918c98a7e44dbe94ebd9fe3e40cddaadb5a93e6a78eb6008b42df237241e538
com.google.guava:failureaccess:1.0.2 8a8f81cf9b359e3f6dfa691a1e776985c061ef2f223c9b2c80753e1b458e8064
org.ow2.asm:asm:9.7.1 8cadd43ac5eb6d09de05faecca38b917a040bb9139c7edeb4cc81c740b713281
com.google.code.findbugs:jsr305:3.0.2 766ad2a0783f2687962c8ad74ceecc38a28b9f72a2d085ee438b7813e928d0c7"""

def dependencies(directory):
    directory.mkdir(parents=True,exist_ok=True)
    files = []
    for line in LOCK.splitlines():
        coordinate, expected = line.split()
        group, name, version = coordinate.split(':')
        file = directory/(name+'.jar')
        if not file.is_file():
            url = f"https://repo.maven.apache.org/maven2/{group.replace('.', '/')}/{name}/{version}/{name}-{version}.jar"
            data = urllib.request.urlopen(url, timeout=90).read()
            if sha256(data).hexdigest() != expected:
                raise ValueError(f"Checksum mismatch for {coordinate}")
            file.write_bytes(data)
        if sha256(file.read_bytes()).hexdigest() != expected:
            raise ValueError(f"Checksum mismatch for {file}")
        files.append(file)
    return files
