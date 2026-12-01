#include "mex.h"
#include "miniz.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <ctype.h>

#ifdef _WIN32
#include <stdlib.h>
#define BSWAP32(x) _byteswap_ulong(x)
#define BSWAP64(x) _byteswap_uint64(x)
#else
#define BSWAP32(x) __builtin_bswap32(x)
#define BSWAP64(x) __builtin_bswap64(x)
#endif

/* Base64 decoding table */
static signed char b64_table[256];
static int b64_initialized = 0;

static void init_b64(void) {
    if (b64_initialized) return;
    memset(b64_table, -1, 256);
    for (int i = 'A'; i <= 'Z'; i++) b64_table[i] = (signed char)(i - 'A');
    for (int i = 'a'; i <= 'z'; i++) b64_table[i] = (signed char)(i - 'a' + 26);
    for (int i = '0'; i <= '9'; i++) b64_table[i] = (signed char)(i - '0' + 52);
    b64_table[(unsigned char)'+'] = 62;
    b64_table[(unsigned char)'/'] = 63;
    b64_initialized = 1;
}

static size_t base64_decode(const char *src, size_t src_len, unsigned char *dst, size_t dst_max) {
    init_b64();
    size_t out_len = 0;
    int val = 0, valb = -8;
    for (size_t i = 0; i < src_len; ++i) {
        unsigned char c = (unsigned char)src[i];
        signed char d = b64_table[c];
        if (d == -1) continue; /* skip whitespace / invalid */
        if (c == '=') break;
        val = (val << 6) | d;
        valb += 6;
        if (valb >= 0) {
            if (out_len < dst_max) {
                dst[out_len++] = (unsigned char)((val >> valb) & 0xFF);
            }
            valb -= 8;
        }
    }
    return out_len;
}

/* Strictly bounded XML attribute finder (guaranteed never to scan beyond tag_end) */
static int find_attribute(const char *tag_start, const char *tag_end, const char *attr_name, char *out_val, size_t max_out) {
    size_t name_len = strlen(attr_name);
    const char *p = tag_start;
    if (!tag_start || !tag_end || tag_end <= tag_start + name_len) return 0;
    const char *limit = tag_end - name_len;
    while (p <= limit) {
        if (memcmp(p, attr_name, name_len) == 0 && (p[name_len] == '=' || isspace((unsigned char)p[name_len]))) {
            const char *eq = p + name_len;
            while (eq < tag_end && isspace((unsigned char)*eq)) eq++;
            if (eq < tag_end && *eq == '=') {
                const char *q = eq + 1;
                while (q < tag_end && isspace((unsigned char)*q)) q++;
                if (q < tag_end && (*q == '"' || *q == '\'')) {
                    char qchar = *q++;
                    const char *val_start = q;
                    while (q < tag_end && *q != qchar) q++;
                    if (q <= tag_end) {
                        size_t vlen = (size_t)(q - val_start);
                        if (vlen >= max_out) vlen = max_out - 1;
                        memcpy(out_val, val_start, vlen);
                        out_val[vlen] = '\0';
                        return 1;
                    }
                }
            }
        }
        p++;
    }
    return 0;
}

static const char *find_in_range(const char *start, const char *end, const char *needle) {
    size_t nlen = strlen(needle);
    if (!start || !end || end < start + nlen) return NULL;
    const char *limit = end - nlen;
    for (const char *p = start; p <= limit; ++p) {
        if (*p == needle[0] && memcmp(p, needle, nlen) == 0) return p;
    }
    return NULL;
}

/* Parsed Scan Representation */
typedef struct {
    double scanNum;
    double msLevel;
    double rt;
    double collisionEnergy;
    double precursorMz;
    char scanType[32];
    char ionMode[8];
    double scanEvent;
    
    double *mz;
    double *intensity;
    size_t numPeaks;
} ParsedScan;

/* Check if collision energy matches requested filter */
static int matches_ce(double ce, const double *targetCE, size_t numCE) {
    if (numCE == 0 || targetCE == NULL) return 1;
    if (mxIsNaN(ce)) return 0;
    for (size_t i = 0; i < numCE; ++i) {
        if (fabs(ce - targetCE[i]) < 0.5) return 1;
    }
    return 0;
}

/* MEX Entry Point */
void mexFunction(int nlhs, mxArray *plhs[], int nrhs, const mxArray *prhs[]) {
    if (nrhs < 1) {
        mexErrMsgIdAndTxt("mex_parse_msdata:invalidInput", "Usage: scan = mex_parse_msdata(filePath, [targetCE])");
    }

    char filePath[4096];
    if (mxGetString(prhs[0], filePath, sizeof(filePath)) != 0) {
        mexErrMsgIdAndTxt("mex_parse_msdata:invalidPath", "filePath must be a valid string.");
    }

    /* Optional target collision energy */
    double *targetCE = NULL;
    size_t numCE = 0;
    if (nrhs >= 2 && !mxIsEmpty(prhs[1])) {
        if (!mxIsDouble(prhs[1])) {
            mexErrMsgIdAndTxt("mex_parse_msdata:invalidCE", "targetCE must be a numeric double array.");
        }
        targetCE = mxGetPr(prhs[1]);
        numCE = mxGetNumberOfElements(prhs[1]);
    }

    /* Open file into memory */
    FILE *fp = fopen(filePath, "rb");
    if (!fp) {
        mexErrMsgIdAndTxt("mex_parse_msdata:fileNotFound", "Failed to open file: %s", filePath);
    }
    fseek(fp, 0, SEEK_END);
    long fsize = ftell(fp);
    fseek(fp, 0, SEEK_SET);

    if (fsize <= 0) {
        fclose(fp);
        mexErrMsgIdAndTxt("mex_parse_msdata:emptyFile", "File is empty: %s", filePath);
    }

    char *buf = (char *)malloc(fsize + 1);
    if (!buf) {
        fclose(fp);
        mexErrMsgIdAndTxt("mex_parse_msdata:outOfMemory", "Could not allocate %ld bytes to buffer file.", fsize);
    }

    size_t bytesRead = fread(buf, 1, fsize, fp);
    buf[bytesRead] = '\0';
    fclose(fp);

    /* Detect file format */
    int isMzXML = 0;
    int isMzML = 0;
    const char *mzxml_tag = strstr(buf, "<mzXML");
    const char *mzml_tag = strstr(buf, "<mzML");
    if (mzxml_tag && (!mzml_tag || mzxml_tag < mzml_tag)) {
        isMzXML = 1;
    } else if (mzml_tag) {
        isMzML = 1;
    } else {
        if (strstr(filePath, ".mzml") || strstr(filePath, ".mzML")) isMzML = 1;
        else isMzXML = 1;
    }

    size_t scanCap = 8192;
    size_t scanCount = 0;
    ParsedScan *scans = (ParsedScan *)malloc(scanCap * sizeof(ParsedScan));
    if (!scans) {
        free(buf);
        mexErrMsgIdAndTxt("mex_parse_msdata:outOfMemory", "Failed to allocate scan memory.");
    }

    /* Dynamic buffers for base64 and inflate */
    size_t raw_cap = 2 * 1024 * 1024;
    size_t decomp_cap = 8 * 1024 * 1024;
    unsigned char *raw_buf = (unsigned char *)malloc(raw_cap);
    unsigned char *decomp_buf = (unsigned char *)malloc(decomp_cap);

    if (isMzXML) {
        const char *p = buf;
        while ((p = strstr(p, "<scan ")) != NULL) {
            const char *tag_end = strchr(p, '>');
            if (!tag_end) break;

            char attr[128];
            double scanNum = 0, msLevel = 1, rt = 0, ce = mxGetNaN(), pmz = mxGetNaN(), se = mxGetNaN();
            char polarity[8] = "";

            if (find_attribute(p, tag_end, "num", attr, sizeof(attr))) scanNum = atof(attr);
            if (find_attribute(p, tag_end, "msLevel", attr, sizeof(attr))) msLevel = atof(attr);
            if (find_attribute(p, tag_end, "retentionTime", attr, sizeof(attr))) {
                double val = 0;
                char *dig = attr;
                while (*dig && !isdigit((unsigned char)*dig) && *dig != '.') dig++;
                val = atof(dig);
                if (strchr(attr, 'M') || strchr(attr, 'm')) rt = val;
                else rt = val / 60.0; /* normalize to minutes */
            }
            if (find_attribute(p, tag_end, "collisionEnergy", attr, sizeof(attr))) ce = atof(attr);
            if (find_attribute(p, tag_end, "polarity", attr, sizeof(attr))) strncpy(polarity, attr, 7);
            if (find_attribute(p, tag_end, "scanEvent", attr, sizeof(attr))) se = atof(attr);

            /* Look for <peaks tag within 1024-byte window after scan header */
            const char *peaks_tag = find_in_range(tag_end, tag_end + 1024, "<peaks");
            if (!peaks_tag) peaks_tag = strstr(tag_end, "<peaks");
            const char *peaks_close = NULL;
            if (peaks_tag) {
                peaks_close = strstr(peaks_tag, "</peaks>");
            }

            /* Precursor m/z for MS2+ (located between scan header and peaks tag) */
            if (msLevel > 1 && peaks_tag) {
                const char *p_mz = find_in_range(tag_end, peaks_tag, "<precursorMz");
                if (p_mz) {
                    const char *close_tag = strchr(p_mz, '>');
                    const char *end_tag = find_in_range(p_mz, peaks_tag, "</precursorMz>");
                    if (close_tag && end_tag && close_tag < end_tag) {
                        char val_buf[64];
                        size_t val_len = (size_t)(end_tag - close_tag - 1);
                        if (val_len >= sizeof(val_buf)) val_len = sizeof(val_buf) - 1;
                        memcpy(val_buf, close_tag + 1, val_len);
                        val_buf[val_len] = '\0';
                        pmz = atof(val_buf);
                    }
                    if (mxIsNaN(ce) && close_tag) {
                        char pce[64];
                        if (find_attribute(p_mz, close_tag, "collisionEnergy", pce, sizeof(pce))) {
                            ce = atof(pce);
                        }
                    }
                }
            }

            /* Filter by CE */
            if (msLevel == 2 && numCE > 0 && !matches_ce(ce, targetCE, numCE)) {
                if (peaks_close) p = peaks_close + 8;
                else p = tag_end + 1;
                continue;
            }

            /* Decode peaks */
            double *mzVec = NULL;
            double *intVec = NULL;
            size_t peakCount = 0;

            if (peaks_tag && peaks_close) {
                const char *ptag_end = strchr(peaks_tag, '>');
                if (ptag_end && ptag_end < peaks_close) {
                    int isZlib = 0, is32 = 1, isBigEndian = 1;
                    char comp[64], prec[32], bo[32];
                    if (find_attribute(peaks_tag, ptag_end, "compressionType", comp, sizeof(comp))) {
                        if (strstr(comp, "zlib") || strstr(comp, "ZLIB")) isZlib = 1;
                    }
                    if (find_attribute(peaks_tag, ptag_end, "precision", prec, sizeof(prec))) {
                        if (atoi(prec) == 64) is32 = 0;
                    }
                    if (find_attribute(peaks_tag, ptag_end, "byteOrder", bo, sizeof(bo))) {
                        if (strstr(bo, "little") || strstr(bo, "LITTLE")) isBigEndian = 0;
                    }

                    const char *b64_start = ptag_end + 1;
                    size_t b64_len = (size_t)(peaks_close - b64_start);

                    /* Decode base64 */
                    size_t raw_need = (b64_len * 3) / 4 + 16;
                    if (raw_need > raw_cap) {
                        raw_cap = raw_need * 2;
                        raw_buf = (unsigned char *)realloc(raw_buf, raw_cap);
                    }
                    size_t raw_len = base64_decode(b64_start, b64_len, raw_buf, raw_cap);

                    /* Decompress if needed */
                    unsigned char *float_bytes = raw_buf;
                    size_t float_bytes_len = raw_len;

                    if (isZlib && raw_len > 0) {
                        mz_ulong dlen = (mz_ulong)decomp_cap;
                        int zres = uncompress(decomp_buf, &dlen, raw_buf, (mz_ulong)raw_len);
                        if (zres == Z_BUF_ERROR) {
                            decomp_cap *= 4;
                            decomp_buf = (unsigned char *)realloc(decomp_buf, decomp_cap);
                            dlen = (mz_ulong)decomp_cap;
                            zres = uncompress(decomp_buf, &dlen, raw_buf, (mz_ulong)raw_len);
                        }
                        if (zres == Z_OK) {
                            float_bytes = decomp_buf;
                            float_bytes_len = dlen;
                        }
                    }

                    if (is32) {
                        peakCount = float_bytes_len / 8; /* 4 bytes mz + 4 bytes int */
                        if (peakCount > 0) {
                            mzVec = (double *)malloc(peakCount * sizeof(double));
                            intVec = (double *)malloc(peakCount * sizeof(double));
                            uint32_t *u32 = (uint32_t *)float_bytes;
                            for (size_t k = 0; k < peakCount; ++k) {
                                uint32_t m_u = u32[2 * k];
                                uint32_t i_u = u32[2 * k + 1];
                                if (isBigEndian) {
                                    m_u = BSWAP32(m_u);
                                    i_u = BSWAP32(i_u);
                                }
                                float m_f, i_f;
                                memcpy(&m_f, &m_u, 4);
                                memcpy(&i_f, &i_u, 4);
                                mzVec[k] = (double)m_f;
                                intVec[k] = (double)i_f;
                            }
                        }
                    } else {
                        peakCount = float_bytes_len / 16; /* 8 bytes mz + 8 bytes int */
                        if (peakCount > 0) {
                            mzVec = (double *)malloc(peakCount * sizeof(double));
                            intVec = (double *)malloc(peakCount * sizeof(double));
                            uint64_t *u64 = (uint64_t *)float_bytes;
                            for (size_t k = 0; k < peakCount; ++k) {
                                uint64_t m_u = u64[2 * k];
                                uint64_t i_u = u64[2 * k + 1];
                                if (isBigEndian) {
                                    m_u = BSWAP64(m_u);
                                    i_u = BSWAP64(i_u);
                                }
                                double m_d, i_d;
                                memcpy(&m_d, &m_u, 8);
                                memcpy(&i_d, &i_u, 8);
                                mzVec[k] = m_d;
                                intVec[k] = i_d;
                            }
                        }
                    }
                }
            }

            if (scanCount >= scanCap) {
                scanCap *= 2;
                scans = (ParsedScan *)realloc(scans, scanCap * sizeof(ParsedScan));
            }
            ParsedScan *ps = &scans[scanCount++];
            ps->scanNum = scanNum;
            ps->msLevel = msLevel;
            ps->rt = rt;
            ps->collisionEnergy = ce;
            ps->precursorMz = pmz;
            strcpy(ps->scanType, (msLevel == 1) ? "Full" : "MS2");
            strcpy(ps->ionMode, polarity);
            ps->scanEvent = se;
            ps->mz = mzVec;
            ps->intensity = intVec;
            ps->numPeaks = peakCount;

            if (peaks_close) p = peaks_close + 8;
            else p = tag_end + 1;
        }
    } else {
        /* mzML Parser */
        const char *p = buf;
        while ((p = strstr(p, "<spectrum ")) != NULL) {
            const char *tag_end = strchr(p, '>');
            if (!tag_end) break;

            const char *spec_close = strstr(p, "</spectrum>");
            if (!spec_close) break;

            char attr[128];
            double scanNum = 0, msLevel = 1, rt = 0, ce = mxGetNaN(), pmz = mxGetNaN(), se = mxGetNaN();
            char polarity[8] = "";
            char scanType[32] = "";

            if (find_attribute(p, tag_end, "id", attr, sizeof(attr))) {
                char *s_scan = strstr(attr, "scan=");
                if (s_scan) scanNum = atof(s_scan + 5);
                else {
                    char *s_spec = strstr(attr, "spectrum=");
                    if (s_spec) scanNum = atof(s_spec + 9);
                }
            }
            if (scanNum == 0 && find_attribute(p, tag_end, "index", attr, sizeof(attr))) {
                scanNum = atof(attr) + 1.0;
            }

            /* Parse cvParams inside <spectrum> */
            const char *cv = p;
            while ((cv = strstr(cv, "<cvParam ")) != NULL && cv < spec_close) {
                const char *cv_end = strchr(cv, '>');
                if (!cv_end || cv_end > spec_close) break;
                char acc[64], val[64], unitName[32];
                if (find_attribute(cv, cv_end, "accession", acc, sizeof(acc))) {
                    val[0] = '\0';
                    unitName[0] = '\0';
                    find_attribute(cv, cv_end, "value", val, sizeof(val));
                    find_attribute(cv, cv_end, "unitName", unitName, sizeof(unitName));

                    if (strcmp(acc, "MS:1000511") == 0) msLevel = atof(val);
                    else if (strcmp(acc, "MS:1000130") == 0) strcpy(polarity, "+");
                    else if (strcmp(acc, "MS:1000129") == 0) strcpy(polarity, "-");
                    else if (strcmp(acc, "MS:1000016") == 0) {
                        double v = atof(val);
                        if (strstr(unitName, "second") || strstr(unitName, "s")) rt = v / 60.0;
                        else rt = v;
                    }
                    else if (strcmp(acc, "MS:1000045") == 0) ce = atof(val);
                    else if (strcmp(acc, "MS:1000744") == 0) pmz = atof(val);
                    else if (strcmp(acc, "MS:1000827") == 0 && mxIsNaN(pmz)) pmz = atof(val);
                    else if (strcmp(acc, "MS:1000498") == 0 || strcmp(acc, "MS:1000579") == 0) strcpy(scanType, "Full");
                    else if (strcmp(acc, "MS:1000580") == 0) strcpy(scanType, "MS2");
                    else if (strcmp(acc, "MS:1000616") == 0) se = atof(val);
                }
                cv = cv_end;
            }

            /* Filter by CE */
            if (msLevel == 2 && numCE > 0 && !matches_ce(ce, targetCE, numCE)) {
                p = spec_close + 11;
                continue;
            }

            /* Decode binaryDataArray elements */
            double *mzVec = NULL;
            double *intVec = NULL;
            size_t mzCount = 0, intCount = 0;

            const char *bdata = p;
            while ((bdata = strstr(bdata, "<binaryDataArray ")) != NULL && bdata < spec_close) {
                const char *bclose = strstr(bdata, "</binaryDataArray>");
                if (!bclose || bclose > spec_close) break;

                int isZlib = 0, is32 = 1, isMz = 0, isInt = 0;
                const char *bcv = bdata;
                while ((bcv = strstr(bcv, "<cvParam ")) != NULL && bcv < bclose) {
                    const char *bcv_end = strchr(bcv, '>');
                    if (!bcv_end || bcv_end > bclose) break;
                    char bacc[64];
                    if (find_attribute(bcv, bcv_end, "accession", bacc, sizeof(bacc))) {
                        if (strcmp(bacc, "MS:1000574") == 0) isZlib = 1;
                        else if (strcmp(bacc, "MS:1000521") == 0) is32 = 1;
                        else if (strcmp(bacc, "MS:1000523") == 0) is32 = 0;
                        else if (strcmp(bacc, "MS:1000514") == 0) isMz = 1;
                        else if (strcmp(bacc, "MS:1000515") == 0) isInt = 1;
                    }
                    bcv = bcv_end;
                }

                const char *bin_tag = strstr(bdata, "<binary>");
                const char *bin_end = strstr(bdata, "</binary>");
                if (bin_tag && bin_end && bin_end < bclose) {
                    const char *b64_start = bin_tag + 8;
                    size_t b64_len = (size_t)(bin_end - b64_start);

                    size_t raw_need = (b64_len * 3) / 4 + 16;
                    if (raw_need > raw_cap) {
                        raw_cap = raw_need * 2;
                        raw_buf = (unsigned char *)realloc(raw_buf, raw_cap);
                    }
                    size_t raw_len = base64_decode(b64_start, b64_len, raw_buf, raw_cap);

                    unsigned char *float_bytes = raw_buf;
                    size_t float_bytes_len = raw_len;

                    if (isZlib && raw_len > 0) {
                        mz_ulong dlen = (mz_ulong)decomp_cap;
                        int zres = uncompress(decomp_buf, &dlen, raw_buf, (mz_ulong)raw_len);
                        if (zres == Z_BUF_ERROR) {
                            decomp_cap *= 4;
                            decomp_buf = (unsigned char *)realloc(decomp_buf, decomp_cap);
                            dlen = (mz_ulong)decomp_cap;
                            zres = uncompress(decomp_buf, &dlen, raw_buf, (mz_ulong)raw_len);
                        }
                        if (zres == Z_OK) {
                            float_bytes = decomp_buf;
                            float_bytes_len = dlen;
                        }
                    }

                    if (isMz) {
                        if (is32) {
                            mzCount = float_bytes_len / 4;
                            mzVec = (double *)malloc(mzCount * sizeof(double));
                            float *f = (float *)float_bytes;
                            for (size_t k = 0; k < mzCount; ++k) mzVec[k] = (double)f[k];
                        } else {
                            mzCount = float_bytes_len / 8;
                            mzVec = (double *)malloc(mzCount * sizeof(double));
                            double *d = (double *)float_bytes;
                            for (size_t k = 0; k < mzCount; ++k) mzVec[k] = d[k];
                        }
                    } else if (isInt) {
                        if (is32) {
                            intCount = float_bytes_len / 4;
                            intVec = (double *)malloc(intCount * sizeof(double));
                            float *f = (float *)float_bytes;
                            for (size_t k = 0; k < intCount; ++k) intVec[k] = (double)f[k];
                        } else {
                            intCount = float_bytes_len / 8;
                            intVec = (double *)malloc(intCount * sizeof(double));
                            double *d = (double *)float_bytes;
                            for (size_t k = 0; k < intCount; ++k) intVec[k] = d[k];
                        }
                    }
                }
                bdata = bclose + 18;
            }

            if (scanCount >= scanCap) {
                scanCap *= 2;
                scans = (ParsedScan *)realloc(scans, scanCap * sizeof(ParsedScan));
            }
            ParsedScan *ps = &scans[scanCount++];
            ps->scanNum = scanNum;
            ps->msLevel = msLevel;
            ps->rt = rt;
            ps->collisionEnergy = ce;
            ps->precursorMz = pmz;
            if (scanType[0] != '\0') strcpy(ps->scanType, scanType);
            else strcpy(ps->scanType, (msLevel == 1) ? "Full" : "MS2");
            strcpy(ps->ionMode, polarity);
            ps->scanEvent = se;
            ps->mz = mzVec;
            ps->intensity = intVec;
            ps->numPeaks = (mzCount < intCount) ? mzCount : intCount;

            p = spec_close + 11;
        }
    }

    free(raw_buf);
    free(decomp_buf);
    free(buf);

    /* Construct MATLAB Struct Array */
    const char *fieldNames[] = {
        "scanNum", "msLevel", "rt", "collisionEnergy", "precursorMz",
        "scanType", "ionMode", "scanEvent", "mz", "intensity"
    };
    int numFields = sizeof(fieldNames) / sizeof(fieldNames[0]);

    mwSize dims[2] = {scanCount, 1};
    plhs[0] = mxCreateStructArray(2, dims, numFields, fieldNames);

    for (size_t i = 0; i < scanCount; ++i) {
        ParsedScan *ps = &scans[i];

        mxSetField(plhs[0], i, "scanNum", mxCreateDoubleScalar(ps->scanNum));
        mxSetField(plhs[0], i, "msLevel", mxCreateDoubleScalar(ps->msLevel));
        mxSetField(plhs[0], i, "rt", mxCreateDoubleScalar(ps->rt));
        mxSetField(plhs[0], i, "collisionEnergy", mxCreateDoubleScalar(ps->collisionEnergy));
        mxSetField(plhs[0], i, "precursorMz", mxCreateDoubleScalar(ps->precursorMz));
        mxSetField(plhs[0], i, "scanType", mxCreateString(ps->scanType));
        mxSetField(plhs[0], i, "ionMode", mxCreateString(ps->ionMode));
        mxSetField(plhs[0], i, "scanEvent", mxCreateDoubleScalar(ps->scanEvent));

        /* mz array */
        mxArray *mzArr = mxCreateDoubleMatrix(ps->numPeaks, 1, mxREAL);
        if (ps->numPeaks > 0 && ps->mz) {
            memcpy(mxGetPr(mzArr), ps->mz, ps->numPeaks * sizeof(double));
        }
        mxSetField(plhs[0], i, "mz", mzArr);

        /* intensity array */
        mxArray *intArr = mxCreateDoubleMatrix(ps->numPeaks, 1, mxREAL);
        if (ps->numPeaks > 0 && ps->intensity) {
            memcpy(mxGetPr(intArr), ps->intensity, ps->numPeaks * sizeof(double));
        }
        mxSetField(plhs[0], i, "intensity", intArr);

        if (ps->mz) free(ps->mz);
        if (ps->intensity) free(ps->intensity);
    }

    free(scans);
}
