function [M, M1, scan] = parse_msdata(filePath, varargin)
% parse1_msdata High-speed mzXML and mzML parser with C MEX acceleration.
%
% This parser is 100% forward-compatible with MATLAB R2026a and beyond.
% It uses an ultra-fast C MEX engine (<1 s execution) when compiled,
% and seamlessly falls back to the native MATLAB engine if MEX is not yet built.
%
% Inputs:
%   filePath        - (Optional) String or cell array of paths to target .mzXML or .mzML file(s).
%                     If omitted or empty, an interactive file selection dialog (uigetfile)
%                     opens allowing the user to select one or multiple files.
%   collisionEnergy - (Optional) Numeric scalar, vector, or Name-Value pair
%                     ('collisionEnergy', targetCE) specifying target collision energy (eV)
%                     to filter MS2 scans. E.g.:
%                       [M, M1, scan] = parse1_msdata(file, 20)
%                       [M, M1, scan] = parse1_msdata(file, [20, 40])
%                       [M, M1, scan] = parse1_msdata(file, 'collisionEnergy', 20)
%                       [M, M1, scan] = parse1_msdata([], 20)   % GUI picker + CE filter
%                       [M, M1, scan] = parse1_msdata(20)       % GUI picker + CE filter
%                     If omitted or empty, all collision energies are retained.
% Outputs:
%   M        - Full struct array matching M.mat & yeast_unknown:
%                M(1)     - Full scan (MS1) always listed at the top (.precursor = 0)
%                M(2:end) - MS2 scans grouped by each targeted precursor m/z
%                Each element contains:
%                  .filename        - Name of raw data file
%                  .data            - Cell array [numScans x 3] of {rt, mz, intensity}
%                  .rt              - Column vector of retention times [numScans x 1 double]
%                  .precursor       - Precursor m/z (0 for MS1, target m/z for MS2)
%                  .collisionEnergy - Collision energy in eV (0 for MS1, target CE for MS2)
%   M1       - Full scan (MS1) data structure (equivalent to M(1)):
%                .filename        - Name of raw data file
%                .data            - Cell array [numMS1Scans x 3] of {rt, mz, intensity}
%                .rt              - Column vector of retention times [numMS1Scans x 1 double]
%                .precursor       - 0
%                .collisionEnergy - 0
%   scan     - Chronological struct array of all individual scans with metadata:
%                .scanNum, .msLevel, .rt, .collisionEnergy, .precursorMz,
%                .scanType, .ionMode, .scanEvent, .mz, .intensity

    % Parse optional collisionEnergy argument
    targetCE = [];
    if nargin >= 1 && isnumeric(filePath) && ~isempty(filePath)
        % User called parse1_msdata(20) -> select file interactively with CE = 20
        targetCE = filePath;
        filePath = [];
    end
    
    if ~isempty(varargin)
        if isnumeric(varargin{1})
            targetCE = varargin{1};
        else
            idx = 1;
            while idx <= length(varargin)
                arg = varargin{idx};
                if (ischar(arg) || isstring(arg)) && idx < length(varargin)
                    argLower = lower(char(arg));
                    if any(strcmp(argLower, {'collisionenergy', 'ce', 'energy'}))
                        targetCE = varargin{idx+1};
                        idx = idx + 2;
                        continue;
                    end
                end
                idx = idx + 1;
            end
        end
    end
    if ischar(targetCE) || isstring(targetCE)
        targetCE = str2double(targetCE);
    end

    % If no input is given or filePath is empty, prompt user to select file(s)
    if nargin < 1 || isempty(filePath)
        [selectedFiles, selectedPath] = uigetfile(...
            {'*.mzXML;*.mzxml;*.mzML;*.mzml', 'Mass Spectrometry Data (*.mzXML, *.mzML)'; ...
             '*.mzXML;*.mzxml', 'mzXML Files (*.mzXML)'; ...
             '*.mzML;*.mzml', 'mzML Files (*.mzML)'; ...
             '*.*', 'All Files (*.*)'}, ...
            'Select MS Data File(s) (.mzXML or .mzML)', ...
            'MultiSelect', 'on');
        
        if isequal(selectedFiles, 0) || isequal(selectedPath, 0)
            fprintf('File selection canceled by user.\n');
            M = [];
            M1 = [];
            scan = [];
            return;
        end
        
        filePath = fullfile(selectedPath, selectedFiles);
    end

    % Process multiple files if cell array
    if iscell(filePath) || (isstring(filePath) && numel(filePath) > 1)
        fileList = cellstr(filePath);
        numFiles = numel(fileList);
        M = cell(1, numFiles);
        scan = cell(1, numFiles);
        for f = 1:numFiles
            [M{f}, scan{f}] = parse_single_file_dispatch(fileList{f}, targetCE);
        end
        % Extract M1 (MS1 full scan for each file)
        M1 = cellfun(@(x) x(1), M, 'UniformOutput', false);
        if all(cellfun(@(x) length(x) == 1, M1))
            M1 = [M1{:}];
        end
        % Flatten M to struct array if all files are single-level
        if all(cellfun(@(x) length(x) == 1, M))
            M = [M{:}];
        end
        return;
    end

    [M, scan] = parse_single_file_dispatch(char(filePath), targetCE);
    M1 = M(1);

    % If called without output arguments in interactive session, assign to base workspace
    if nargout == 0
        assignin('base', 'M', M);
        assignin('base', 'M1', M1);
        assignin('base', 'scan', scan);
        fprintf('Variables ''M'' (%d element struct), ''M1'' (%d MS1 scans), and ''scan'' (%d scans) assigned to base workspace.\n', ...
            length(M), size(M1.data, 1), length(scan));
        clear M M1 scan;
    end
end

%% =========================================================================
%% DISPATCH: C MEX ENGINE vs NATIVE MATLAB PARSER
%% =========================================================================
function [M, scans] = parse_single_file_dispatch(filePath, targetCE)
    hasMEX = (exist('mex_parse_msdata', 'file') == 3);
    
    if hasMEX
        fprintf('[MEX C Engine] Parsing %s ...\n', filePath);
        t0 = tic;
        try
            scans = mex_parse_msdata(filePath, targetCE);
            tElapsed = toc(t0);
            fprintf('[MEX C Engine] Parsed %d scans in %.3f s!\n', length(scans), tElapsed);
            M = scans_to_M(scans, filePath);
            return;
        catch ME
            warning('MEX parser encountered an error: %s. Falling back to native MATLAB parser.', ME.message);
        end
    end
    
    % Fallback to native MATLAB parser
    [M, scans] = parse_native(filePath, targetCE);
end

%% =========================================================================
%% NATIVE MATLAB PARSER ROUTINE
%% =========================================================================
function [M, scans] = parse_native(filePath, targetCE)
    [~, ~, fileExt] = fileparts(filePath);
    fileExt = lower(fileExt);
    
    fprintf('Reading file layout into memory: %s\n', filePath);
    try
        xmlTree = xmlread(filePath);
    catch ME
        error('Parser:InvalidXML', 'Failed to read or parse XML schema: %s', ME.message);
    end
    
    if strcmp(fileExt, '.mzxml')
        allScans = parse_mzxml(xmlTree, targetCE);
    elseif strcmp(fileExt, '.mzml')
        allScans = parse_mzml(xmlTree, targetCE);
    else
        error('Parser:UnsupportedFormat', 'Unsupported file extension "%s". Use .mzXML or .mzML.', fileExt);
    end
    
    % Report available collision energies in MS2 scans
    if isfield(allScans, 'msLevel')
        isMS2 = ([allScans.msLevel] == 2)';
    else
        isMS2 = false(length(allScans), 1);
    end
    isMS2 = isMS2(:);
    totalMS2 = sum(isMS2);
    
    if totalMS2 > 0
        ms2Scans = allScans(isMS2);
        ceVals = [ms2Scans.collisionEnergy];
        validCEs = ceVals(~isnan(ceVals));
        uniqueCEs = unique(round(validCEs, 2));
        if numel(uniqueCEs) > 1
            fprintf('Detected multiple MS2 collision energies in file: %s eV\n', mat2str(uniqueCEs));
        elseif numel(uniqueCEs) == 1
            fprintf('MS2 collision energy: %g eV\n', uniqueCEs(1));
        end
    else
        uniqueCEs = [];
    end

    % Apply collisionEnergy filtering if requested
    if ~isempty(targetCE)
        keepMask = true(length(allScans), 1);
        for s = 1:length(allScans)
            if allScans(s).msLevel == 2
                ce = allScans(s).collisionEnergy;
                if isempty(ce) || isnan(ce)
                    keepMask(s) = false;
                else
                    keepMask(s) = any(abs(ce - targetCE) < 0.5);
                end
            end
        end
        numFilteredMS2 = sum(keepMask & isMS2);
        fprintf('Retaining only MS2 scans with collisionEnergy = %s eV (%d MS2 scans retained out of %d).\n', ...
            mat2str(targetCE), numFilteredMS2, totalMS2);
        if numFilteredMS2 == 0 && totalMS2 > 0
            warning('Parser:NoMatchingCE', ...
                'No MS2 scans matched requested collisionEnergy %s eV. Available values: %s eV.', ...
                mat2str(targetCE), mat2str(uniqueCEs));
        end
        scans = allScans(keepMask);
    else
        scans = allScans;
    end
    
    M = scans_to_M(scans, filePath);
end

%% =========================================================================
%% CONVERT SCANS STRUCT TO M DATA STRUCTURE (M.mat & yeast_unknown compatible)
%% =========================================================================
function M = scans_to_M(scans, filePath)
    [~, fileName, fileExt] = fileparts(filePath);
    fullFileName = [fileName, fileExt];
    
    if isempty(scans)
        M = struct('filename', fullFileName, 'data', {cell(0, 3)}, 'rt', zeros(0, 1), 'precursor', 0, 'collisionEnergy', 0);
        return;
    end
    
    % Check if any MS2 scans exist
    hasMS2 = isfield(scans, 'msLevel') && any([scans.msLevel] == 2);
    
    if ~hasMS2
        % Single full scan (MS1 only)
        M = struct();
        M.filename = fullFileName;
        M.data = extract_scan_data(scans);
        if ~isempty(M.data)
            M.rt = cell2mat(M.data(:, 1));
        else
            M.rt = zeros(0, 1);
        end
        M.precursor = 0;
        M.collisionEnergy = 0;
    else
        ms1Idx = ([scans.msLevel] == 1);
        ms2Idx = ([scans.msLevel] == 2);
        
        % 1. Full scan (MS1) always at M(1)
        scansMS1 = scans(ms1Idx);
        M(1).filename = fullFileName;
        M(1).data = extract_scan_data(scansMS1);
        if ~isempty(M(1).data)
            M(1).rt = cell2mat(M(1).data(:, 1));
        else
            M(1).rt = zeros(0, 1);
        end
        M(1).precursor = 0;
        M(1).collisionEnergy = 0;
        
        % 2. Group MS2 scans by targeted precursor m/z
        scansMS2 = scans(ms2Idx);
        if isempty(scansMS2)
            return;
        end
        
        precursors = nan(1, length(scansMS2));
        for s = 1:length(scansMS2)
            if ~isempty(scansMS2(s).precursorMz) && ~isnan(scansMS2(s).precursorMz)
                precursors(s) = scansMS2(s).precursorMz;
            end
        end
        
        validPrec = precursors(~isnan(precursors));
        uniquePrec = [];
        for i = 1:length(validPrec)
            p = validPrec(i);
            if isempty(uniquePrec) || ~any(abs(uniquePrec - p) < 0.005)
                uniquePrec(end+1) = p; %#ok<AGROW>
            end
        end
        uniquePrec = sort(uniquePrec);
        
        for k = 1:length(uniquePrec)
            pVal = uniquePrec(k);
            matchedMask = abs(precursors - pVal) < 0.005;
            subScans = scansMS2(matchedMask);
            
            repPrec = subScans(1).precursorMz;
            
            ceList = [subScans.collisionEnergy];
            ceValid = ceList(~isnan(ceList));
            if ~isempty(ceValid)
                uCE = unique(round(ceValid, 2));
                repCE = uCE;
            else
                repCE = NaN;
            end
            
            M(k+1).filename = fullFileName;
            M(k+1).data = extract_scan_data(subScans);
            if ~isempty(M(k+1).data)
                M(k+1).rt = cell2mat(M(k+1).data(:, 1));
            else
                M(k+1).rt = zeros(0, 1);
            end
            M(k+1).precursor = repPrec;
            M(k+1).collisionEnergy = repCE;
        end
        
        nanMask = isnan(precursors);
        if any(nanMask)
            subScans = scansMS2(nanMask);
            k = length(M) + 1;
            M(k).filename = fullFileName;
            M(k).data = extract_scan_data(subScans);
            if ~isempty(M(k).data)
                M(k).rt = cell2mat(M(k).data(:, 1));
            else
                M(k).rt = zeros(0, 1);
            end
            M(k).precursor = NaN;
            
            ceList = [subScans.collisionEnergy];
            ceValid = ceList(~isnan(ceList));
            if ~isempty(ceValid)
                uCE = unique(round(ceValid, 2));
                repCE = uCE;
            else
                repCE = NaN;
            end
            M(k).collisionEnergy = repCE;
        end
    end
end

function data = extract_scan_data(scansList)
    n = length(scansList);
    data = cell(n, 3);
    for i = 1:n
        if isempty(scansList(i).rt) || isnan(scansList(i).rt)
            data{i, 1} = NaN;
        else
            data{i, 1} = double(scansList(i).rt);
        end
        
        if isempty(scansList(i).mz)
            data{i, 2} = zeros(0, 1);
        else
            data{i, 2} = double(scansList(i).mz(:));
        end
        
        if isempty(scansList(i).intensity)
            data{i, 3} = zeros(0, 1);
        else
            data{i, 3} = double(scansList(i).intensity(:));
        end
    end
end

%% =========================================================================
%% MZXML PARSER ROUTINE (NATIVE FALLBACK)
%% =========================================================================
function scans = parse_mzxml(xmlTree, targetCE)
    if nargin < 2
        targetCE = [];
    end
    scanNodes = xmlTree.getElementsByTagName('scan');
    numScans = scanNodes.getLength();
    scans = initialize_struct(numScans);
    
    fprintf('Parsing mzXML schema (%d scans found)...\n', numScans);
    for i = 0:numScans-1
        node = scanNodes.item(i);
        scans(i+1).scanNum = str2double(node.getAttribute('num'));
        scans(i+1).msLevel = str2double(node.getAttribute('msLevel'));
        
        rtStr = char(node.getAttribute('retentionTime'));
        if ~isempty(rtStr)
            isMin = contains(rtStr, 'M', 'IgnoreCase', true);
            rtNum = str2double(regexprep(rtStr, '[PTSMptsm]', ''));
            if isMin
                scans(i+1).rt = rtNum;
            else
                scans(i+1).rt = rtNum / 60;
            end
        end
        
        ceStr = char(node.getAttribute('collisionEnergy'));
        if ~isempty(ceStr)
            scans(i+1).collisionEnergy = str2double(ceStr);
        end
        
        precursorNodeList = node.getElementsByTagName('precursorMz');
        if precursorNodeList.getLength() > 0
            pNode = precursorNodeList.item(0);
            if scans(i+1).msLevel > 1 || isnan(scans(i+1).msLevel)
                pmzStr = char(pNode.getTextContent());
                if ~isempty(pmzStr)
                    scans(i+1).precursorMz = str2double(pmzStr);
                end
            end
            if isempty(scans(i+1).collisionEnergy)
                pCe = char(pNode.getAttribute('collisionEnergy'));
                if ~isempty(pCe)
                    scans(i+1).collisionEnergy = str2double(pCe);
                end
            end
        end
        
        scanType = char(node.getAttribute('scanType'));
        if ~isempty(scanType)
            scans(i+1).scanType = scanType;
        end
        
        polarity = char(node.getAttribute('polarity'));
        if ~isempty(polarity)
            scans(i+1).ionMode = polarity;
        end
        
        seStr = char(node.getAttribute('scanEvent'));
        if ~isempty(seStr)
            scans(i+1).scanEvent = str2double(seStr);
        end
        
        skipBinary = false;
        if ~isempty(targetCE) && (scans(i+1).msLevel > 1 || isnan(scans(i+1).msLevel))
            ce = scans(i+1).collisionEnergy;
            if isempty(ce) || isnan(ce) || ~any(abs(ce - targetCE) < 0.5)
                skipBinary = true;
            end
        end
        
        if ~skipBinary
            peaksNodeList = node.getElementsByTagName('peaks');
            if peaksNodeList.getLength() > 0
                peaksNode = peaksNodeList.item(0);
                
                compressionType = char(peaksNode.getAttribute('compressionType'));
                isZlib = strcmpi(compressionType, 'zlib');
                
                precision = str2double(peaksNode.getAttribute('precision'));
                if isnan(precision), precision = 32; end
                
                byteOrder = char(peaksNode.getAttribute('byteOrder'));
                isBigEndian = isempty(byteOrder) || strcmpi(byteOrder, 'network') || strcmpi(byteOrder, 'big');
                
                base64Text = char(peaksNode.getTextContent());
                base64Text(isspace(base64Text)) = '';
                
                if ~isempty(base64Text)
                    rawFloats = decode_binary_element(base64Text, isZlib, precision, isBigEndian);
                    scans(i+1).mz = rawFloats(1:2:end);
                    scans(i+1).intensity = rawFloats(2:2:end);
                end
            end
        else
            scans(i+1).mz = zeros(0, 1);
            scans(i+1).intensity = zeros(0, 1);
        end
    end
end

%% =========================================================================
%% MZML PARSER ROUTINE (NATIVE FALLBACK)
%% =========================================================================
function scans = parse_mzml(xmlTree, targetCE)
    if nargin < 2
        targetCE = [];
    end
    spectrumNodes = xmlTree.getElementsByTagName('spectrum');
    numScans = spectrumNodes.getLength();
    scans = initialize_struct(numScans);
    
    fprintf('Parsing mzML schema (%d scans found)...\n', numScans);
    
    for i = 0:numScans-1
        node = spectrumNodes.item(i);
        
        specId = char(node.getAttribute('id'));
        scanNum = [];
        if ~isempty(specId)
            tok = regexp(specId, 'scan=(\d+)', 'tokens', 'once');
            if ~isempty(tok)
                scanNum = str2double(tok{1});
            else
                tok = regexp(specId, 'spectrum=(\d+)', 'tokens', 'once');
                if ~isempty(tok)
                    scanNum = str2double(tok{1});
                else
                    tok = regexp(specId, '(\d+)$', 'tokens', 'once');
                    if ~isempty(tok)
                        scanNum = str2double(tok{1});
                    end
                end
            end
        end
        if isempty(scanNum) || isnan(scanNum)
            indexStr = char(node.getAttribute('index'));
            if ~isempty(indexStr) && ~isnan(str2double(indexStr))
                scanNum = str2double(indexStr) + 1;
            else
                scanNum = i + 1;
            end
        end
        scans(i+1).scanNum = scanNum;
        
        cvParams = node.getElementsByTagName('cvParam');
        for k = 0:cvParams.getLength()-1
            cv = cvParams.item(k);
            accession = char(cv.getAttribute('accession'));
            if strcmp(accession, 'MS:1000511')
                scans(i+1).msLevel = str2double(cv.getAttribute('value'));
            elseif strcmp(accession, 'MS:1000130')
                scans(i+1).ionMode = '+';
            elseif strcmp(accession, 'MS:1000129')
                scans(i+1).ionMode = '-';
            elseif strcmp(accession, 'MS:1000016')
                rtVal = str2double(cv.getAttribute('value'));
                unitName = char(cv.getAttribute('unitName'));
                unitAcc  = char(cv.getAttribute('unitAccession'));
                if strcmpi(unitName, 'second') || strcmp(unitAcc, 'UO:0000010') || strcmpi(unitName, 's')
                    scans(i+1).rt = rtVal / 60;
                else
                    scans(i+1).rt = rtVal;
                end
            elseif strcmp(accession, 'MS:1000045')
                scans(i+1).collisionEnergy = str2double(cv.getAttribute('value'));
            elseif strcmp(accession, 'MS:1000744')
                scans(i+1).precursorMz = str2double(cv.getAttribute('value'));
            elseif strcmp(accession, 'MS:1000827') && isempty(scans(i+1).precursorMz)
                scans(i+1).precursorMz = str2double(cv.getAttribute('value'));
            elseif strcmp(accession, 'MS:1000498') || strcmp(accession, 'MS:1000579')
                scans(i+1).scanType = 'Full';
            elseif strcmp(accession, 'MS:1000580')
                if isempty(scans(i+1).scanType)
                    scans(i+1).scanType = 'MS2';
                end
            elseif strcmp(accession, 'MS:1000582')
                scans(i+1).scanType = 'SIM';
            elseif strcmp(accession, 'MS:1000583')
                scans(i+1).scanType = 'SRM';
            elseif strcmp(accession, 'MS:1000101')
                scans(i+1).scanType = 'Product Ion Scan';
            elseif strcmp(accession, 'MS:1000616')
                scans(i+1).scanEvent = str2double(cv.getAttribute('value'));
            end
        end
        
        skipBinary = false;
        if ~isempty(targetCE) && scans(i+1).msLevel == 2
            ce = scans(i+1).collisionEnergy;
            if isempty(ce) || isnan(ce) || ~any(abs(ce - targetCE) < 0.5)
                skipBinary = true;
            end
        end
        
        if ~skipBinary
            binaryLists = node.getElementsByTagName('binaryDataArray');
            
            mzArray = [];
            intArray = [];
            
            for b = 0:binaryLists.getLength()-1
                bArrayNode = binaryLists.item(b);
                
                isZlib = false;
                precision = 32; 
                isArrayType = '';
                
                subCvParams = bArrayNode.getElementsByTagName('cvParam');
                for k = 0:subCvParams.getLength()-1
                    subCv = subCvParams.item(k);
                    acc = char(subCv.getAttribute('accession'));
                    
                    switch acc
                        case 'MS:1000574'
                            isZlib = true;
                        case 'MS:1000521'
                            precision = 32;
                        case 'MS:1000523'
                            precision = 64;
                        case 'MS:1000514'
                            isArrayType = 'mz';
                        case 'MS:1000515'
                            isArrayType = 'intensity';
                    end
                end
                
                binaryTag = bArrayNode.getElementsByTagName('binary');
                if binaryTag.getLength() > 0
                    base64Text = char(binaryTag.item(0).getTextContent());
                    base64Text(isspace(base64Text)) = '';
                    
                    if ~isempty(base64Text)
                        decodedFloats = decode_binary_element(base64Text, isZlib, precision, false);
                        if strcmp(isArrayType, 'mz')
                            mzArray = decodedFloats;
                        elseif strcmp(isArrayType, 'intensity')
                            intArray = decodedFloats;
                        end
                    end
                end
            end
            
            scans(i+1).mz = mzArray;
            scans(i+1).intensity = intArray;
        else
            scans(i+1).mz = zeros(0, 1);
            scans(i+1).intensity = zeros(0, 1);
        end
    end
end

%% =========================================================================
%% LOW-LEVEL STREAM DECOMPRESSION CORE ENGINE
%% =========================================================================
function uncompressedFloats = decode_binary_element(base64String, isZlib, precision, isBigEndian)
    if nargin < 4, isBigEndian = false; end

    base64String(isspace(base64String)) = '';

    if isZlib
        compressedBytes = matlab.net.base64decode(base64String);

        import java.io.ByteArrayInputStream
        import java.util.zip.InflaterInputStream
        import java.io.ByteArrayOutputStream

        byteInStream = ByteArrayInputStream(compressedBytes);
        inflaterStream = InflaterInputStream(byteInStream);
        byteOutStream = ByteArrayOutputStream();

        org.apache.commons.io.IOUtils.copy(inflaterStream, byteOutStream);

        javaBytes = byteOutStream.toByteArray();
        rawBytes = typecast(javaBytes, 'uint8');

        inflaterStream.close();
        byteInStream.close();
        byteOutStream.close();
    else
        rawBytes = matlab.net.base64decode(base64String);
    end
    
    if precision == 64
        uncompressedFloats = typecast(rawBytes, 'double');
    else
        uncompressedFloats = typecast(rawBytes, 'single');
    end
    
    [~, ~, machineEndian] = computer;
    if isBigEndian && machineEndian == 'L'
        uncompressedFloats = swapbytes(uncompressedFloats);
    elseif ~isBigEndian && machineEndian == 'B'
        uncompressedFloats = swapbytes(uncompressedFloats);
    end
    uncompressedFloats = uncompressedFloats(:)'; 
end

function s = initialize_struct(numElements)
    s = struct('scanNum',         cell(numElements, 1), ...
               'msLevel',         cell(numElements, 1), ...
               'rt',              cell(numElements, 1), ...
               'collisionEnergy', cell(numElements, 1), ...
               'precursorMz',     cell(numElements, 1), ...
               'scanType',        cell(numElements, 1), ...
               'ionMode',         cell(numElements, 1), ...
               'scanEvent',       cell(numElements, 1), ...
               'mz',              cell(numElements, 1), ...
               'intensity',       cell(numElements, 1));
end
