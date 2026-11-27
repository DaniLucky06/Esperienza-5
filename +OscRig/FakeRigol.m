classdef FakeRigol < handle
    %FAKERIGOL Offline stand-in for the TCP link to an MSO2000A/DS2000A.
    %
    % Implements just enough of the SCPI command set (and of the tcpclient
    % interface: writeline / readline / read / flush / NumBytesAvailable /
    % Timeout) to exercise OscRig.RigolMSO2010A without any instrument:
    %
    %   fake = OscRig.FakeRigol;
    %   Osc  = OscRig.RigolMSO2010A(fake);
    %   data = Osc.get_wavMemory('channel',1,'method','CONT');
    %
    % The emulated signal is an exact sine, so a test can compare what the
    % driver returns against fake.voltageAt(t) and catch a wrong time base,
    % a wrong TMC header offset or a wrong level-to-volt conversion.

    properties
        Timeout    double = 10

        % --- emulated instrument state ---------------------------------
        memDepth   double = 70000      % points per acquisition
        timeScale  double = 1e-3       % s/div, 14 divisions on screen
        vScale     double = 1          % V/div, 8 divisions, yinc = vScale/25
        amplitude  double = 2          % V, of the emulated sine
        frequency  double = 1e3        % Hz, of the emulated sine

        % Firmware flavours worth testing both ways
        xorigFollowsStart (1,1) logical = false  % XORigin tracks :WAV:STARt
        asciiHeader       (1,1) logical = true   % ASCii answers carry #N<...>

        % Block reading (manual "Mode 2") without :WAV:BEGin returns an
        % empty block on some firmware - including this lab's MSO2010A.
        %   'ok'      block reading works as the manual describes
        %   'needBeg' empty until :WAV:BEGin has been sent (what we measured)
        %   'dead'    always empty without :WAV:BEGin, never recovers
        blockReading char {mustBeMember(blockReading,{'ok','needBeg','dead'})} = 'ok'

        % :ACQ:MDEPth is only accepted while the instrument is running;
        % sent in the STOP state it is silently ignored.
        mdepNeedsRun (1,1) logical = true

        % Numero massimo di punti davvero rileggibili. Normalmente coincide
        % con memDepth; metterlo piu' piccolo simula uno strumento che
        % dichiara una profondita' ma ne serve meno, cosi' si verifica che
        % il driver si adatti invece di chiedere troppo e ricevere zero.
        maxReadable double = Inf

        % Quante volte :WAV:STAT? risponde "READ,0" (motore avviato ma
        % niente ancora pronto) prima di servire il primo blocco. Lo
        % strumento vero lo fa con le memorie profonde: oltre ~14000 punti
        % serve tempo per preparare i dati.
        stagingPolls double = 0

        % Quante volte :WAV:STAT? risponde "IDLE,0" pur avendo ancora dati
        % nel buffer. E' il caso estremo di una cosa gia' misurata: il
        % contatore di :WAV:STAT? non coincide con quanto poi arriva. Serve
        % a verificare che il driver esegua comunque la :WAV:DATA? finale
        % prescritta da S10 (manuale 2-364) invece di chiudere a zero punti.
        idlePolls double = 0

        % Con trigger EXT e nessun impulso esterno: lo strumento resta in
        % attesa, la memoria (ri-armata dal cambio di profondita') e' vuota,
        % ma lo SCHERMO conserva la traccia disegnata prima. E' il
        % comportamento osservato sullo strumento.
        extTrigger (1,1) logical = true

        % Dimensione delle fette in lettura continua. Lo strumento vero non
        % usa il massimo della Tabella 2-1: consegna qualche migliaio di
        % punti per volta, in quantita' irregolari, e il contatore di
        % :WAV:STAT? NON coincide con quanto poi arriva (misurato: annuncia
        % READ,12288 e consegna 14336). Inf = usa il massimo teorico.
        contSlice double = Inf

        % Which analog channels are displayed. Two channels on means the
        % memory is shared (non-interleave) and halves the depth available.
        chanDisplay (1,2) logical = [true true]

        % --- settings reported by get_setupReport ----------------------
        timeOffset  double = 0
        coupling    cell   = {'DC','DC'}
        impedance   cell   = {'OMEG','OMEG'}
        probeRatio  double = [1 1]
        trigMode    char   = 'EDGE'
        trigSource  char   = 'CHAN1'

        % measurements the emulator declares invalid, by mnemonic, so a
        % test can check that 9.9e37 becomes NaN
        invalidMeasures cell = {'MAR','MPAR'}

        % Items currently shown on screen. Querying one enables it; the
        % instrument keeps only the last five (manual 2-154), and
        % :MEAS:CLE wipes them.
        enabledMeasures cell = {}

        % :CLEar cancella le tracce a schermo. Se lo strumento e' fermo
        % nessuno le ridisegna, e una lettura in NORM non trova niente.
        displayCleared (1,1) logical = false

        nDataQueries double = 0        % how many :WAV:DATA? were served
        log cell = {}                  % every command received, for assertions
        errors cell = {}               % coda di :SYST:ERR?
    end

    properties (SetAccess = private)
        source   double = 1
        mode     char   = 'NORM'
        format   char   = 'BYTE'
        startPt  double = 1
        stopPt   double = 1400
        running  (1,1) logical = true
        acqType  char   = 'NORM'
        averages double = 2
        trigSweep char  = 'AUTO'
        contActive (1,1) logical = false
        contCursor double = 1
        statPolled (1,1) logical = false
    end

    properties (Access = private)
        outBuf uint8 = uint8([])
        pollsLeft double = 0       % risposte "READ,0" ancora da dare
        idleLeft double = 0        % risposte "IDLE,0" ancora da dare
    end

    properties (Dependent)
        NumBytesAvailable
    end

    properties (Constant, Access = private)
        MAXPTS = struct('BYTE',250000,'WORD',125000,'ASC',15625)
        NDIV_H = 14    % horizontal divisions
    end

    methods
        function n = get.NumBytesAvailable(obj)
            n = numel(obj.outBuf);
        end

        % -----------------------------------------------------------------
        %  tcpclient-compatible interface
        % -----------------------------------------------------------------
        function writeline(obj,message)
            obj.handleCommand(strtrim(char(message)));
        end

        function line = readline(obj)
            idx = find(obj.outBuf == 10,1,'first');
            if isempty(idx)
                error('FakeRigol:noData','readline with an empty buffer.');
            end
            line = string(char(obj.outBuf(1:idx-1)));
            obj.outBuf(1:idx) = [];
        end

        function data = read(obj,count,datatype)
            arguments
                obj
                count double = numel(obj.outBuf)
                datatype char = 'uint8'
            end
            if ~strcmp(datatype,'uint8')
                error('FakeRigol:datatype','Only uint8 reads are emulated.');
            end
            count = min(count,numel(obj.outBuf));
            data = obj.outBuf(1:count);
            obj.outBuf(1:count) = [];
        end

        function flush(obj,~)
            obj.outBuf = uint8([]);
        end

        % -----------------------------------------------------------------
        %  ground truth for the tests
        % -----------------------------------------------------------------
        function tf = sawCommand(obj,pattern)
            tf = any(~cellfun(@isempty,regexpi(obj.log,pattern,'once')));
        end

        function clearLog(obj)
            obj.log = {};
        end

        function v = voltageAt(obj,t)
            v = obj.amplitude*sin(2*pi*obj.frequency*t);
        end

        function y = yincrement(obj)
            y = obj.vScale/25;
        end

        function r = sampleRate(obj)
            r = obj.memDepth/(obj.NDIV_H*obj.timeScale);
        end
    end

    methods (Access = private)

        function put(obj,text)
            obj.outBuf = [obj.outBuf, uint8(text), uint8(10)];
        end

        function putBlock(obj,bytes)
            % IEEE-488.2 definite length block + LF terminator
            header = sprintf('#9%09d',numel(bytes));
            obj.outBuf = [obj.outBuf, uint8(header), uint8(bytes(:)'), uint8(10)];
        end

        function n = screenPoints(~)
            n = 1400;
        end

        function [xinc,xorig] = xAxis(obj)
            if obj.isRawRead()
                xinc  = 1/obj.sampleRate();
                xorig = -obj.memDepth/2*xinc;
            else
                xinc  = obj.timeScale/100;
                xorig = -obj.NDIV_H/2*obj.timeScale;
            end
            if obj.xorigFollowsStart
                xorig = xorig + (obj.startPt-1)*xinc;
            end
        end

        function tf = isRawRead(obj)
            tf = strcmp(obj.mode,'RAW') || (strcmp(obj.mode,'MAX') && ~obj.running);
        end

        function n = recordPoints(obj)
            if obj.isRawRead()
                n = obj.memDepth;
            else
                n = obj.screenPoints();
            end
        end

        function lvl = levels(obj,idx)
            % 8-bit levels the instrument would have stored at those indices
            [xinc,xorig] = obj.xAxis();
            if obj.xorigFollowsStart
                xorig = xorig - (obj.startPt-1)*xinc;   % back to record origin
            end
            t = xorig + (idx(:)-1)*xinc;
            v = obj.voltageAt(t) * (obj.source == 1) + ...
                0.5*obj.voltageAt(t) * (obj.source ~= 1);
            lvl = round(v/obj.yincrement()) + 127;
            lvl = min(max(lvl,0),255);
        end

        function clampRange(obj)
            n = obj.recordPoints();
            if obj.isRawRead()
                n = min(n,obj.maxReadable);
            end
            obj.startPt = min(max(round(obj.startPt),1),n);
            obj.stopPt  = min(max(round(obj.stopPt),obj.startPt),n);
        end

        function serveMeasure(obj,up,arg)
            % :MEAS:<item>? <source> - values derived from the emulated
            % sine so a test can check them. Items listed in
            % invalidMeasures answer 9.9e37, like a real invalid reading.
            tok = regexp(up,'^:MEAS:([A-Z0-9]+)','tokens','once');
            if isempty(tok)
                return
            end
            item = tok{1};

            % :MEAS:CLE ALL | ITEMn - svuota il display
            if strcmp(item,'CLE')
                if strcmp(strtrim(arg),'ALL') || isempty(strtrim(arg))
                    obj.enabledMeasures = {};
                else
                    n = str2double(erase(strtrim(arg),'ITEM'));
                    if ~isnan(n) && n >= 1 && n <= numel(obj.enabledMeasures)
                        obj.enabledMeasures(n) = [];
                    end
                end
                return
            end

            % leggere o impostare una misura la ATTIVA sul display, e lo
            % strumento tiene solo le ultime cinque
            if ~any(strcmp(item,obj.enabledMeasures))
                obj.enabledMeasures{end+1} = item;
                if numel(obj.enabledMeasures) > 5
                    obj.enabledMeasures(1) = [];
                end
            end

            % the command keeps its argument after the '?', so the query
            % mark is inside the string, not at the end
            if ~contains(up,'?')
                return      % setter: enables the measurement, nothing to store
            end

            if any(strcmp(item,obj.invalidMeasures))
                obj.put('9.9e37');
                return
            end

            % CH2 is emulated at half the amplitude of CH1 (see levels)
            gain = 1;
            if contains(upper(arg),'CHAN2') && ~contains(upper(arg),'CHAN1')
                gain = 0.5;
            end
            A = obj.amplitude*gain;

            switch item
                case 'VPP',  v = 2*A;
                case 'VMAX', v = A;
                case 'VMIN', v = -A;
                case 'VAMP', v = 2*A;
                case 'VTOP', v = A;
                case 'VBAS', v = -A;
                case 'VAVG', v = 0;
                case {'VRMS','PVRM'}, v = A/sqrt(2);
                case {'OVER','PRES'}, v = 0;
                case 'PER',  v = 1/obj.frequency;
                case 'FREQ', v = obj.frequency;
                case {'RTIM','FTIM'}, v = 0.1/obj.frequency;
                case {'PWID','NWID'}, v = 0.5/obj.frequency;
                case {'PDUT','NDUT'}, v = 50;
                case {'RPH','FPH'},   v = 0;
                case {'RDEL','FDEL'}, v = 0;
                otherwise
                    obj.put('9.9e37');
                    return
            end
            obj.put(sprintf('%.6e',v));
        end

        function n = sliceNow(obj)
            % fette irregolari come sullo strumento, deterministiche
            if isinf(obj.contSlice)
                n = obj.maxPerRead();
                return
            end
            jitter = 0.6 + 0.8*mod(obj.nDataQueries*7,10)/10;   % 0.6 .. 1.32
            n = max(1,round(obj.contSlice*jitter));
        end

        function tf = realTrigger(obj)
            % Esiste un trigger vero, cioe' un segnale che soddisfa la
            % condizione? Non dipende dal modo di sweep: in AUTO, se questo
            % e' falso, lo strumento si auto-scatena (manuale 2-289) e lo
            % stato diventa AUTO invece di TD.
            if startsWith(obj.trigSource,'EXT')
                tf = obj.extTrigger;
                return
            end
            n = str2double(erase(obj.trigSource,{'CHANNEL','CHAN'}));
            if ~isnan(n) && n >= 1 && n <= 2
                tf = obj.chanDisplay(n);
            else
                tf = true;
            end
        end

        function tf = noTriggerNow(obj)
            % In AUTO lo strumento si auto-triggera, quindi un trigger c'e'
            % sempre. Altrimenti manca se la sorgente e' un canale spento,
            % o se e' EXT e l'impulso esterno non arriva.
            if strncmpi(obj.trigSweep,'AUTO',4)
                tf = false;
                return
            end
            if startsWith(obj.trigSource,'EXT')
                tf = ~obj.extTrigger;
                return
            end
            n = str2double(erase(obj.trigSource,{'CHANNEL','CHAN'}));
            tf = ~isnan(n) && n >= 1 && n <= 2 && ~obj.chanDisplay(n);
        end

        function d = validDepths(obj)
            if nnz(obj.chanDisplay) < 2
                d = [14000 140000 1400000 14000000 56000000];   % interleave
            else
                d = [7000 70000 700000 7000000 28000000];       % shared
            end
        end

        function snapDepth(obj)
            % after a channel is switched on or off the stored depth may
            % belong to the other set; move it to the matching value
            d = obj.validDepths();
            if any(obj.memDepth == d)
                return
            end
            if nnz(obj.chanDisplay) < 2
                obj.memDepth = obj.memDepth*2;    % 70000 -> 140000
            else
                obj.memDepth = obj.memDepth/2;    % 140000 -> 70000
            end
            if ~any(obj.memDepth == d)
                obj.memDepth = d(1);
            end
        end

        function n = chanIndexOf(~,up)
            tok = regexp(up,'^:CHAN(?:NEL)?([12])','tokens','once');
            if isempty(tok)
                n = 1;
            else
                n = str2double(tok{1});
            end
        end

        function n = maxPerRead(obj)
            switch obj.format
                case 'BYTE', n = obj.MAXPTS.BYTE;
                case 'WORD', n = obj.MAXPTS.WORD;
                otherwise,   n = obj.MAXPTS.ASC;
            end
        end

        function serveData(obj)
            obj.nDataQueries = obj.nDataQueries + 1;
            obj.clampRange();

            % Trigger assente. La MEMORIA e' vuota perche' ri-armata; lo
            % SCHERMO invece conserva la traccia disegnata, ed e' per questo
            % che la voce "1400 (schermo)" continua a funzionare. Con la
            % sorgente su un canale spento non c'e' nemmeno quella (manuale
            % 2-289, "no waveform is displayed").
            if obj.noTriggerNow()
                srcOff = ~startsWith(obj.trigSource,'EXT');
                if obj.isRawRead() || srcOff
                    obj.putBlock(uint8([]));
                    return
                end
            end

            % schermo cancellato e strumento fermo: non c'e' nessuna traccia
            % da leggere
            if ~obj.isRawRead() && obj.displayCleared && ~obj.running
                obj.putBlock(uint8([]));
                return
            end

            % firmware that needs the waveform engine started, and possibly
            % polled with :WAV:STAT?, before it hands over memory data
            if obj.isRawRead()
                switch obj.blockReading
                    case 'needBeg'
                        ready = obj.contActive;
                    case 'dead'
                        ready = obj.contActive && obj.statPolled;
                    otherwise
                        ready = true;
                end
                obj.statPolled = false;
                if ~ready
                    obj.putBlock(uint8([]));
                    return
                end
            end

            if obj.contActive
                first = obj.contCursor;
                % In lettura continua lo strumento decide la fetta e NON
                % rispetta il massimo della Tabella 2-1: misurati 301007
                % byte in un blocco con il limite documentato a 250000.
                sliceLen = obj.sliceNow();
                last  = min(first + sliceLen - 1, obj.stopPt);
                obj.contCursor = last + 1;
            else
                first = obj.startPt;
                last  = min(first + obj.maxPerRead() - 1, obj.stopPt);
            end

            if last < first
                obj.putBlock(uint8([]));
                return
            end

            lvl = obj.levels(first:last);

            switch obj.format
                case 'BYTE'
                    obj.putBlock(uint8(lvl));
                case 'WORD'
                    % low byte valid, high byte zero, little endian
                    pairs = zeros(1,2*numel(lvl));
                    pairs(1:2:end) = lvl;
                    obj.putBlock(uint8(pairs));
                otherwise % ASCii: actual volts, comma separated
                    volts = (lvl - 127)*obj.yincrement();
                    txt = strjoin(compose('%.6e',volts(:)'),',');
                    if obj.asciiHeader
                        obj.put(sprintf('#9%09d%s',numel(txt),txt));
                    else
                        obj.put(txt);
                    end
            end
        end

        function handleCommand(obj,cmd)
            obj.log{end+1} = cmd;
            up = upper(cmd);
            [head,arg] = strtok(up);
            arg = strtrim(arg);
            rawArg = strtrim(extractAfter([cmd,' '],numel(head)));

            switch true
                case strcmp(up,'*IDN?')
                    obj.put('RIGOL TECHNOLOGIES,MSO2102A,FAKE0000,00.03.04.SP2');

                case strcmp(up,':CLEAR') || strcmp(up,':CLE')
                    obj.displayCleared = true;
                case strcmp(up,':RUN')
                    obj.running = true;
                    obj.displayCleared = false;   % acquisendo ridisegna
                case strcmp(up,':STOP')
                    % fermando si congela la traccia che c'e' a schermo:
                    % se stava acquisendo, qualcosa ha ridisegnato
                    if obj.running
                        obj.displayCleared = false;
                    end
                    obj.running = false;
                case any(strcmp(up,{':SINGLE',':SING'}))
                    obj.running = false;   % triggers immediately

                % ---- acquisition ------------------------------------------
                case startsWith(up,':ACQ:TYPE?') || startsWith(up,':ACQUIRE:TYPE?')
                    obj.put(obj.acqType);
                case startsWith(up,':ACQ:TYPE') || startsWith(up,':ACQUIRE:TYPE')
                    obj.acqType = arg;
                case startsWith(up,':ACQ:AVER?')
                    obj.put(sprintf('%d',obj.averages));
                case startsWith(up,':ACQ:AVER')
                    obj.averages = str2double(arg);
                case startsWith(up,':ACQ:AALIAS?')
                    obj.put('0');
                case startsWith(up,':ACQ:AALIAS')
                    % accepted, nothing to emulate
                case startsWith(up,':ACQ:MDEP?')
                    obj.put(sprintf('%d',obj.memDepth));
                case startsWith(up,':SYST:ERR')
                    if isempty(obj.errors)
                        obj.put('0,"No error"');
                    else
                        e = obj.errors{1};
                        obj.errors(1) = [];
                        obj.put(sprintf('%d,"%s"',e{1},e{2}));
                    end
                case strcmp(up,'*CLS')
                    obj.errors = {};
                case startsWith(up,':ACQ:MDEP')
                    % the instrument only accepts a new memory depth while
                    % it is running; in STOP the command is ignored
                    if obj.mdepNeedsRun && ~obj.running
                        return
                    end
                    if strcmp(arg,'AUTO')
                        return
                    end
                    % ... and only values from the set that matches the
                    % current interleave state (manual 2-12). A value from
                    % the wrong set is ignored: the depth stays put.
                    want = str2double(arg);
                    if ~any(want == obj.validDepths())
                        % lo strumento rifiuta e mostra "parameters
                        % overranges", mettendolo nella coda errori
                        obj.errors{end+1} = {-222,'Data out of range'};
                        return
                    end
                    obj.memDepth = want;
                case startsWith(up,':ACQ:SRAT') || startsWith(up,':ACQUIRE:SRAT')
                    obj.put(sprintf('%.6e',obj.sampleRate()));

                % ---- trigger ----------------------------------------------
                case startsWith(up,':TRIG:STAT')
                    % Manuale 2-289: se il trigger c'e' lo strumento mostra
                    % TD; se non c'e', in AUTO si auto-scatena e mostra
                    % AUTO, in NORMal/SINGle resta in attesa e mostra WAIT.
                    if ~obj.running
                        obj.put('STOP');
                    elseif obj.realTrigger()
                        obj.put('TD');
                    elseif strncmpi(obj.trigSweep,'AUTO',4)
                        obj.put('AUTO');
                    else
                        obj.put('WAIT');
                    end
                case startsWith(up,':TRIG:SWE?')
                    obj.put(obj.trigSweep);
                case startsWith(up,':TRIG:SWE')
                    obj.trigSweep = arg;
                case startsWith(up,':TRIG:EDG:LEV?')
                    obj.put('0.000000e+00');
                case startsWith(up,':TRIG:MODE?')
                    obj.put(obj.trigMode);
                case startsWith(up,':TRIG:MODE')
                    obj.trigMode = arg;
                case startsWith(up,':TRIG:EDG:SOUR?')
                    obj.put(obj.trigSource);
                case startsWith(up,':TRIG:EDG:SOUR')
                    obj.trigSource = erase(arg,'NEL');
                case startsWith(up,':TRIG:')
                    % MODE / EDG:SOUR / EDG:SLOP / EDG:LEV setters
                    if endsWith(up,'?')
                        obj.put('0');
                    end

                % ---- timebase and channels --------------------------------
                case startsWith(up,':TIM:MODE?')
                    obj.put('MAIN');
                case startsWith(up,':TIM:MAIN:SCAL?')
                    obj.put(sprintf('%.6e',obj.timeScale));
                case startsWith(up,':TIM:MAIN:SCAL')
                    obj.timeScale = str2double(arg);
                case startsWith(up,':TIM:MAIN:OFFS?') || startsWith(up,':TIM:OFFS?')
                    obj.put(sprintf('%.6e',obj.timeOffset));
                case startsWith(up,':TIM:MAIN:OFFS') || startsWith(up,':TIM:OFFS')
                    obj.timeOffset = str2double(arg);
                case startsWith(up,':CHAN') && contains(up,':COUP')
                    n = obj.chanIndexOf(up);
                    if endsWith(up,'?')
                        obj.put(obj.coupling{n});
                    else
                        obj.coupling{n} = upper(strtrim(arg));
                    end
                case startsWith(up,':CHAN') && contains(up,':IMP')
                    n = obj.chanIndexOf(up);
                    if endsWith(up,'?')
                        obj.put(obj.impedance{n});
                    else
                        obj.impedance{n} = upper(strtrim(arg));
                    end
                case startsWith(up,':CHAN') && contains(up,':PROB')
                    n = obj.chanIndexOf(up);
                    if endsWith(up,'?')
                        obj.put(sprintf('%.6e',obj.probeRatio(n)));
                    else
                        obj.probeRatio(n) = str2double(arg);
                    end
                case startsWith(up,':CHAN') && contains(up,':DISP')
                    n = obj.chanIndexOf(up);
                    if endsWith(up,'?')
                        obj.put(sprintf('%d',obj.chanDisplay(n)));
                    else
                        obj.chanDisplay(n) = any(strcmpi(strtrim(arg),{'ON','1'}));
                        % leaving interleave behind can invalidate the
                        % current depth; the instrument snaps to the
                        % matching value of the other set
                        obj.snapDepth();
                    end
                case startsWith(up,':CHAN') && endsWith(up,'?')
                    if contains(up,':SCAL')
                        obj.put(sprintf('%.6e',obj.vScale));
                    else
                        obj.put('0.000000e+00');
                    end
                case startsWith(up,':CHAN')
                    if contains(up,':SCAL')
                        obj.vScale = str2double(arg);
                    end
                case startsWith(up,':MEAS:')
                    obj.serveMeasure(up,arg);

                % ---- waveform ---------------------------------------------
                case startsWith(up,':WAV:SOUR?') || startsWith(up,':WAVEFORM:SOUR?')
                    obj.put(sprintf('CHAN%d',obj.source));
                case startsWith(up,':WAV:SOUR') || startsWith(up,':WAVEFORM:SOUR')
                    obj.source = str2double(erase(arg,{'CHANNEL','CHAN'}));
                case startsWith(up,':WAV:MODE?') || startsWith(up,':WAVEFORM:MODE?')
                    obj.put(obj.mode);
                case startsWith(up,':WAV:MODE') || startsWith(up,':WAVEFORM:MODE')
                    obj.mode = arg(1:min(4,numel(arg)));
                    obj.mode = regexprep(obj.mode,'^NORMAL?$','NORM');
                    obj.clampRange();
                case startsWith(up,':WAV:FORM?') || startsWith(up,':WAVEFORM:FORM?')
                    obj.put(obj.format);
                case startsWith(up,':WAV:FORM') || startsWith(up,':WAVEFORM:FORM')
                    if startsWith(arg,'ASC')
                        obj.format = 'ASC';
                    else
                        obj.format = arg(1:4);
                    end
                % lo strumento accetta sia :WAV:STAR? sia :WAVeform:STARt?:
                % il '?' va cercato a parte, altrimenti la forma lunga
                % (STARt) non viene riconosciuta e resta senza risposta
                case startsWith(up,':WAV:STAR') || startsWith(up,':WAVEFORM:STAR')
                    if contains(up,'?')
                        obj.put(sprintf('%d',obj.startPt));
                    else
                        obj.startPt = str2double(arg);
                        obj.clampRange();
                    end
                case startsWith(up,':WAV:STOP') || startsWith(up,':WAVEFORM:STOP')
                    if contains(up,'?')
                        obj.put(sprintf('%d',obj.stopPt));
                    else
                        obj.stopPt = str2double(arg);
                        obj.clampRange();
                    end
                case startsWith(up,':WAV:POIN?') || startsWith(up,':WAVEFORM:POIN?')
                    obj.put(sprintf('%d',obj.stopPt-obj.startPt+1));
                case startsWith(up,':WAV:POIN') || startsWith(up,':WAVEFORM:POIN')
                    obj.stopPt = obj.startPt + str2double(arg) - 1;
                    obj.clampRange();
                case startsWith(up,':WAV:XINC') || startsWith(up,':WAVEFORM:XINC')
                    [xinc,~] = obj.xAxis();
                    obj.put(sprintf('%.6e',xinc));
                case startsWith(up,':WAV:XOR') || startsWith(up,':WAVEFORM:XOR')
                    [~,xorig] = obj.xAxis();
                    obj.put(sprintf('%.6e',xorig));
                case startsWith(up,':WAV:XREF') || startsWith(up,':WAVEFORM:XREF')
                    obj.put('0');
                case startsWith(up,':WAV:YINC') || startsWith(up,':WAVEFORM:YINC')
                    obj.put(sprintf('%.6e',obj.yincrement()));
                case startsWith(up,':WAV:YOR') || startsWith(up,':WAVEFORM:YOR')
                    obj.put('0');
                case startsWith(up,':WAV:YREF') || startsWith(up,':WAVEFORM:YREF')
                    obj.put('127');
                case startsWith(up,':WAV:PRE') || startsWith(up,':WAVEFORM:PRE')
                    obj.clampRange();
                    [xinc,xorig] = obj.xAxis();
                    fmtCode = find(strcmp(obj.format,{'BYTE','WORD','ASC'}))-1;
                    typeCode = 0;
                    if obj.isRawRead(), typeCode = 2; end
                    obj.put(sprintf('%d,%d,%d,1,%.6e,%.6e,0,%.6e,0,127', ...
                        fmtCode,typeCode,obj.stopPt-obj.startPt+1, ...
                        xinc,xorig,obj.yincrement()));
                case startsWith(up,':WAV:RES') || startsWith(up,':WAVEFORM:RES')
                    obj.contCursor = obj.startPt;
                    obj.contActive = false;
                case startsWith(up,':WAV:BEG') || startsWith(up,':WAVEFORM:BEG')
                    obj.contActive = true;
                    obj.contCursor = obj.startPt;
                    obj.pollsLeft = obj.stagingPolls;
                    obj.idleLeft  = obj.idlePolls;
                case startsWith(up,':WAV:END') || startsWith(up,':WAVEFORM:END')
                    obj.contActive = false;
                case startsWith(up,':WAV:STAT') || startsWith(up,':WAVEFORM:STAT')
                    obj.statPolled = true;
                    % risponde IDLE,0 pur avendo dati nel buffer
                    if obj.idleLeft > 0
                        obj.idleLeft = obj.idleLeft - 1;
                        obj.put('IDLE,0');
                        return
                    end
                    % motore avviato ma niente ancora pronto
                    if obj.pollsLeft > 0
                        obj.pollsLeft = obj.pollsLeft - 1;
                        obj.put('READ,0');
                        return
                    end
                    remaining = max(0,obj.stopPt - obj.contCursor + 1);
                    if remaining > obj.maxPerRead()
                        % annuncia meno di quanto poi consegnera', come fa
                        % lo strumento vero
                        obj.put(sprintf('READ,%d',min(remaining, ...
                            max(1,round(0.85*obj.sliceNow())))));
                    else
                        obj.put(sprintf('IDLE,%d',remaining));
                    end
                case startsWith(up,':WAV:DATA?') || startsWith(up,':WAVEFORM:DATA?')
                    obj.serveData();

                otherwise
                    if endsWith(up,'?')
                        error('FakeRigol:unknownQuery', ...
                            'Unemulated query "%s".',cmd);
                    end
                    % unknown setter: silently accepted, like the instrument
                    rawArg; %#ok<VUNUS>
            end
        end

    end
end
